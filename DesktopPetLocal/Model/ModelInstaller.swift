import Combine
import CryptoKit
import Foundation

protocol ModelDownloading: Sendable {
    func download(
        from url: URL,
        to destination: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws
}

protocol FileHashing: Sendable {
    func sha256(ofFileAt url: URL) throws -> String
}

protocol DiskSpaceChecking: Sendable {
    func availableBytes(at url: URL) throws -> Int64
}

enum ModelInstallerError: Error, Equatable, LocalizedError {
    case insufficientDiskSpace(required: Int64, available: Int64)
    case checksumMismatch(expected: String, actual: String)
    case httpStatus(Int)

    var errorDescription: String? {
        switch self {
        case let .insufficientDiskSpace(required, available):
            let formatter = ByteCountFormatter()
            return "Not enough disk space: \(formatter.string(fromByteCount: required)) required, \(formatter.string(fromByteCount: available)) available."
        case .checksumMismatch:
            return "The downloaded model failed verification. Delete it and try again."
        case let .httpStatus(status):
            return "The model download failed with HTTP status \(status)."
        }
    }
}

@MainActor
final class ModelInstaller: ObservableObject {
    enum Phase: Equatable {
        case idle
        case downloading(Double)
        case installing
        case failed(String)
    }

    static let diskSpaceMarginBytes: Int64 = 64 * 1024 * 1024

    @Published private(set) var phases: [String: Phase] = [:]

    let catalog: [ModelCatalogEntry]
    private let store: ModelStore
    private let downloader: any ModelDownloading
    private let hasher: any FileHashing
    private let diskSpace: any DiskSpaceChecking
    private let temporaryDirectory: URL
    private var tasks: [String: Task<Void, Never>] = [:]
    private var generations: [String: UInt64] = [:]

    init(
        catalog: [ModelCatalogEntry],
        store: ModelStore,
        downloader: any ModelDownloading = URLSessionModelDownloader(),
        hasher: any FileHashing = CryptoKitFileHasher(),
        diskSpace: any DiskSpaceChecking = VolumeDiskSpaceChecker(),
        temporaryDirectory: URL = FileManager.default.temporaryDirectory
    ) {
        self.catalog = catalog
        self.store = store
        self.downloader = downloader
        self.hasher = hasher
        self.diskSpace = diskSpace
        self.temporaryDirectory = temporaryDirectory
    }

    func phase(for entry: ModelCatalogEntry) -> Phase {
        phases[entry.id] ?? .idle
    }

    func download(_ entry: ModelCatalogEntry) {
        guard tasks[entry.id] == nil else { return }
        let generation = (generations[entry.id] ?? 0) &+ 1
        generations[entry.id] = generation
        phases[entry.id] = .downloading(0)
        tasks[entry.id] = Task { [weak self] in
            guard let self else { return }
            await self.runDownload(entry, generation: generation)
            self.tasks[entry.id] = nil
        }
    }

    private func runDownload(_ entry: ModelCatalogEntry, generation: UInt64) async {
        let partial = temporaryDirectory.appending(path: "\(entry.id).\(generation).partial")
        do {
            let available = try diskSpace.availableBytes(at: store.modelsDirectory)
            guard available >= entry.byteCount + Self.diskSpaceMarginBytes else {
                throw ModelInstallerError.insufficientDiskSpace(
                    required: entry.byteCount + Self.diskSpaceMarginBytes,
                    available: available
                )
            }
            try await downloader.download(from: entry.url, to: partial) { progress in
                Task { @MainActor [weak self] in
                    guard
                        let self,
                        self.generations[entry.id] == generation,
                        case .downloading = self.phases[entry.id]
                    else { return }
                    self.phases[entry.id] = .downloading(progress)
                }
            }
            guard generations[entry.id] == generation else {
                try? FileManager.default.removeItem(at: partial)
                return
            }
            phases[entry.id] = .installing
            let hasher = self.hasher
            let digest = try await Task.detached { try hasher.sha256(ofFileAt: partial) }.value
            guard digest.lowercased() == entry.sha256.lowercased() else {
                throw ModelInstallerError.checksumMismatch(
                    expected: entry.sha256,
                    actual: digest
                )
            }
            guard generations[entry.id] == generation else {
                try? FileManager.default.removeItem(at: partial)
                return
            }
            let destination = store.fileURL(for: entry)
            if FileManager.default.fileExists(atPath: destination.path) {
                _ = try FileManager.default.replaceItemAt(destination, withItemAt: partial)
            } else {
                try FileManager.default.moveItem(at: partial, to: destination)
            }
            phases[entry.id] = .idle
        } catch is CancellationError {
            try? FileManager.default.removeItem(at: partial)
            if generations[entry.id] == generation { phases[entry.id] = .idle }
        } catch {
            try? FileManager.default.removeItem(at: partial)
            if generations[entry.id] == generation {
                phases[entry.id] = Task.isCancelled ? .idle : .failed(error.localizedDescription)
            }
        }
    }

    func cancel(_ entry: ModelCatalogEntry) {
        generations[entry.id] = (generations[entry.id] ?? 0) &+ 1
        tasks[entry.id]?.cancel()
        phases[entry.id] = .idle
    }

    func cancelAll() {
        let activeIDs = Array(tasks.keys)
        for id in activeIDs {
            generations[id] = (generations[id] ?? 0) &+ 1
            tasks[id]?.cancel()
            phases[id] = .idle
        }
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: temporaryDirectory,
            includingPropertiesForKeys: nil
        )) ?? []
        for id in activeIDs {
            let prefix = "\(id)."
            let suffix = ".partial"
            for url in contents {
                let name = url.lastPathComponent
                guard name.hasPrefix(prefix), name.hasSuffix(suffix) else { continue }
                let generation = name.dropFirst(prefix.count).dropLast(suffix.count)
                guard UInt64(generation) != nil else { continue }
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    func delete(_ entry: ModelCatalogEntry) throws {
        generations[entry.id] = (generations[entry.id] ?? 0) &+ 1
        tasks[entry.id]?.cancel()
        let url = store.fileURL(for: entry)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        phases[entry.id] = .idle
    }
}

struct URLSessionModelDownloader: ModelDownloading {
    let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func download(
        from url: URL,
        to destination: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let delegate = ModelDownloadProgressDelegate(progress: progress)
        let (temporaryURL, response) = try await session.download(from: url, delegate: delegate)
        if let http = response as? HTTPURLResponse,
           !(200..<300).contains(http.statusCode) {
            throw ModelInstallerError.httpStatus(http.statusCode)
        }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: temporaryURL, to: destination)
        progress(1)
    }
}

private final class ModelDownloadProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let progress: @Sendable (Double) -> Void

    init(progress: @escaping @Sendable (Double) -> Void) {
        self.progress = progress
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        progress(min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {}
}

struct CryptoKitFileHasher: FileHashing {
    func sha256(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

struct VolumeDiskSpaceChecker: DiskSpaceChecking {
    func availableBytes(at url: URL) throws -> Int64 {
        let values = try url.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey]
        )
        return values.volumeAvailableCapacityForImportantUsage ?? 0
    }
}
