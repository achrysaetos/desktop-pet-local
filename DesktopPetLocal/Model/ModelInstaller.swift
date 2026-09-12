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

enum ModelInstallerError: Error, Equatable {
    case insufficientDiskSpace(required: Int64, available: Int64)
    case checksumMismatch(expected: String, actual: String)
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
            let digest = try hasher.sha256(ofFileAt: partial)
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
        let (bytes, response) = try await session.bytes(from: url)
        if let http = response as? HTTPURLResponse,
           !(200..<300).contains(http.statusCode) {
            throw ChatEngineError.httpStatus(http.statusCode)
        }
        _ = FileManager.default.createFile(atPath: destination.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destination)
        var written: Int64 = 0
        var buffer = Data()
        let expected = response.expectedContentLength
        do {
            for try await byte in bytes {
                buffer.append(byte)
                if buffer.count >= 1 << 18 {
                    try handle.write(contentsOf: buffer)
                    written += Int64(buffer.count)
                    buffer.removeAll(keepingCapacity: true)
                    if expected > 0 {
                        progress(min(1, Double(written) / Double(expected)))
                    }
                }
            }
            if !buffer.isEmpty {
                try handle.write(contentsOf: buffer)
                written += Int64(buffer.count)
            }
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
        progress(1)
    }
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
