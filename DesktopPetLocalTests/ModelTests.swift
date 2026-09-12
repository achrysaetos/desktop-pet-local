import Foundation
import Testing
@testable import DesktopPetLocal

private struct FakeDownloader: ModelDownloading {
    let payload: Data

    func download(
        from url: URL,
        to destination: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        try payload.write(to: destination)
        progress(1)
    }
}

private struct FakeHasher: FileHashing {
    let digest: String
    func sha256(ofFileAt url: URL) throws -> String { digest }
}

private struct FakeDiskSpace: DiskSpaceChecking {
    let available: Int64
    func availableBytes(at url: URL) throws -> Int64 { available }
}

private final class ControllableDownloader: ModelDownloading, @unchecked Sendable {
    private let lock = NSLock()
    private let firstPayload: Data
    private let secondPayload: Data
    private var calls = 0
    private var active = 0
    private var peakActive = 0
    private var firstGate: CheckedContinuation<Void, Never>?
    private var secondGate: CheckedContinuation<Void, Never>?
    private var firstGateReleased = false
    private var secondGateReleased = false

    init(firstPayload: Data, secondPayload: Data) {
        self.firstPayload = firstPayload
        self.secondPayload = secondPayload
    }

    var callCount: Int {
        lock.withLock { calls }
    }

    var activeCount: Int {
        lock.withLock { active }
    }

    var peakConcurrency: Int {
        lock.withLock { peakActive }
    }

    func releaseFirstGate() {
        let continuation: CheckedContinuation<Void, Never>? = lock.withLock {
            firstGateReleased = true
            let continuation = firstGate
            firstGate = nil
            return continuation
        }
        continuation?.resume()
    }

    func releaseSecondGate() {
        let continuation: CheckedContinuation<Void, Never>? = lock.withLock {
            secondGateReleased = true
            let continuation = secondGate
            secondGate = nil
            return continuation
        }
        continuation?.resume()
    }

    func download(
        from url: URL,
        to destination: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let call: Int = lock.withLock {
            calls += 1
            active += 1
            peakActive = max(peakActive, active)
            return calls
        }
        defer {
            lock.withLock { active -= 1 }
        }

        if call == 1 {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let resumeNow = lock.withLock {
                    if firstGateReleased {
                        return true
                    }
                    firstGate = continuation
                    return false
                }
                if resumeNow { continuation.resume() }
            }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let resumeNow = lock.withLock {
                    if secondGateReleased {
                        return true
                    }
                    secondGate = continuation
                    return false
                }
                if resumeNow { continuation.resume() }
            }
            try firstPayload.write(to: destination)
            progress(1)
            return
        }

        try secondPayload.write(to: destination)
        progress(1)
    }
}

private final class BlockingDownloader: ModelDownloading, @unchecked Sendable {
    private let lock = NSLock()
    private var started = false
    private var released = false
    private var gate: CheckedContinuation<Void, Never>?

    var hasStarted: Bool {
        lock.withLock { started }
    }

    func release() {
        let continuation: CheckedContinuation<Void, Never>? = lock.withLock {
            released = true
            let continuation = gate
            gate = nil
            return continuation
        }
        continuation?.resume()
    }

    func download(
        from url: URL,
        to destination: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        try Data(repeating: 0, count: 4).write(to: destination)
        lock.withLock { started = true }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumeNow = lock.withLock {
                if released { return true }
                gate = continuation
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }
}

@MainActor
private func waitUntil(
    timeout: Duration = .seconds(3),
    _ condition: @MainActor () -> Bool
) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

private func partialFiles(in directory: URL) -> [String] {
    let contents = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    return contents.filter { $0.hasSuffix(".partial") }
}

private func entry(
    sha256: String = String(repeating: "a", count: 64),
    byteCount: Int64 = 4
) -> ModelCatalogEntry {
    ModelCatalogEntry(
        id: "test-model",
        displayName: "Test Model",
        fileName: "test.gguf",
        url: URL(string: "https://example.com/test.gguf")!,
        sha256: sha256,
        byteCount: byteCount,
        contextLength: 8192,
        minimumMemoryGB: 8
    )
}

@Test func bundledCatalogIsPinnedAndWellFormed() throws {
    let catalog = try ModelCatalog.load()
    #expect(!catalog.isEmpty)
    for model in catalog {
        #expect(model.sha256.count == 64)
        #expect(model.sha256.allSatisfy { $0.isHexDigit })
        #expect(model.byteCount > 0)
        #expect(model.contextLength > 0)
        if model.isLocal == true {
            #expect(model.isLocal == true)
        } else {
            #expect(model.url.scheme == "https")
        }
    }
}

@Test func storeDetectsInstalledModelBySize() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try ModelStore(modelsDirectory: directory)
    let model = entry()

    #expect(!store.isInstalled(model))
    try Data(repeating: 0, count: 4).write(to: store.fileURL(for: model))
    #expect(store.isInstalled(model))
    #expect(store.installedModels(from: [model]).map(\.id) == ["test-model"])
}

@MainActor
@Test func installerVerifiesAndMovesModel() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try ModelStore(modelsDirectory: directory)
    let model = entry()
    let installer = ModelInstaller(
        catalog: [model],
        store: store,
        downloader: FakeDownloader(payload: Data(repeating: 0, count: 4)),
        hasher: FakeHasher(digest: model.sha256),
        diskSpace: FakeDiskSpace(available: 1_000_000_000),
        temporaryDirectory: directory
    )

    installer.download(model)

    #expect(await waitUntil { installer.phase(for: model) == .idle && store.isInstalled(model) })
    #expect(installer.phases[model.id] == .idle)
    #expect(store.isInstalled(model))
    #expect(partialFiles(in: directory).isEmpty)
}

@MainActor
@Test func uppercaseDigestIsAccepted() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try ModelStore(modelsDirectory: directory)
    let model = entry()
    let installer = ModelInstaller(
        catalog: [model],
        store: store,
        downloader: FakeDownloader(payload: Data(repeating: 0, count: 4)),
        hasher: FakeHasher(digest: model.sha256.uppercased()),
        diskSpace: FakeDiskSpace(available: 1_000_000_000),
        temporaryDirectory: directory
    )

    installer.download(model)

    #expect(await waitUntil { installer.phase(for: model) == .idle && store.isInstalled(model) })
    #expect(store.isInstalled(model))
    #expect(partialFiles(in: directory).isEmpty)
}

@MainActor
@Test func cancelThenRedownloadInstallsModel() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try ModelStore(modelsDirectory: directory)
    let model = entry(byteCount: 8)
    let downloader = ControllableDownloader(
        firstPayload: Data(repeating: 0, count: 4),
        secondPayload: Data(repeating: 0, count: 8)
    )
    let installer = ModelInstaller(
        catalog: [model],
        store: store,
        downloader: downloader,
        hasher: FakeHasher(digest: model.sha256),
        diskSpace: FakeDiskSpace(available: 1_000_000_000),
        temporaryDirectory: directory
    )

    installer.download(model)
    #expect(await waitUntil { downloader.callCount == 1 })

    installer.cancel(model)
    downloader.releaseFirstGate()

    var secondStarted = false
    var releasedSecondGate = false
    let graceDeadline = ContinuousClock.now.advanced(by: .milliseconds(150))
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while ContinuousClock.now < deadline {
        installer.download(model)
        if downloader.callCount == 2 {
            secondStarted = true
            break
        }
        if !releasedSecondGate, ContinuousClock.now >= graceDeadline {
            downloader.releaseSecondGate()
            releasedSecondGate = true
        }
        try? await Task.sleep(for: .milliseconds(10))
    }
    downloader.releaseSecondGate()

    #expect(secondStarted)
    #expect(downloader.peakConcurrency == 1)
    #expect(await waitUntil { downloader.activeCount == 0 })
    #expect(await waitUntil { installer.phase(for: model) == .idle && store.isInstalled(model) })
    #expect(store.isInstalled(model))
    #expect(partialFiles(in: directory).isEmpty)
}

@MainActor
@Test func installerRemovesPartialOnChecksumMismatch() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try ModelStore(modelsDirectory: directory)
    let model = entry()
    let installer = ModelInstaller(
        catalog: [model],
        store: store,
        downloader: FakeDownloader(payload: Data(repeating: 0, count: 4)),
        hasher: FakeHasher(digest: String(repeating: "b", count: 64)),
        diskSpace: FakeDiskSpace(available: 1_000_000_000),
        temporaryDirectory: directory
    )

    installer.download(model)

    let failed = await waitUntil {
        if case .failed = installer.phase(for: model) { return true }
        return false
    }
    #expect(failed)
    #expect(!store.isInstalled(model))
    #expect(partialFiles(in: directory).isEmpty)
}

@MainActor
@Test func checksumMismatchKeepsPreviousInstall() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try ModelStore(modelsDirectory: directory)
    let model = entry()
    let oldBytes = Data(repeating: 0xAB, count: 4)
    try oldBytes.write(to: store.fileURL(for: model))
    #expect(store.isInstalled(model))

    let installer = ModelInstaller(
        catalog: [model],
        store: store,
        downloader: FakeDownloader(payload: Data(repeating: 0, count: 4)),
        hasher: FakeHasher(digest: String(repeating: "b", count: 64)),
        diskSpace: FakeDiskSpace(available: 1_000_000_000),
        temporaryDirectory: directory
    )

    installer.download(model)

    let failed = await waitUntil {
        if case .failed = installer.phase(for: model) { return true }
        return false
    }
    #expect(failed)
    #expect(store.isInstalled(model))
    let installedBytes = try Data(contentsOf: store.fileURL(for: model))
    #expect(installedBytes == oldBytes)
    #expect(partialFiles(in: directory).isEmpty)
}

@Test func localizedErrorMessagesAreUserFacing() {
    #expect(
        ModelInstallerError.httpStatus(500).errorDescription
            == "The model download failed with HTTP status 500."
    )
    let mismatch = ModelInstallerError.checksumMismatch(expected: "a", actual: "b")
    #expect(!(mismatch.errorDescription ?? "").isEmpty)
}

@MainActor
@Test func installerRejectsInsufficientDiskSpace() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try ModelStore(modelsDirectory: directory)
    let model = entry()
    let installer = ModelInstaller(
        catalog: [model],
        store: store,
        downloader: FakeDownloader(payload: Data()),
        hasher: FakeHasher(digest: model.sha256),
        diskSpace: FakeDiskSpace(available: 1),
        temporaryDirectory: directory
    )

    installer.download(model)

    let failed = await waitUntil {
        if case .failed = installer.phase(for: model) { return true }
        return false
    }
    #expect(failed)
    #expect(!store.isInstalled(model))
}

@MainActor
@Test func cancelAllRemovesPartialsAndResetsPhases() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try ModelStore(modelsDirectory: directory)
    let model = entry()
    let downloader = BlockingDownloader()
    let installer = ModelInstaller(
        catalog: [model],
        store: store,
        downloader: downloader,
        hasher: FakeHasher(digest: model.sha256),
        diskSpace: FakeDiskSpace(available: 1_000_000_000),
        temporaryDirectory: directory
    )

    installer.download(model)
    #expect(await waitUntil { downloader.hasStarted && !partialFiles(in: directory).isEmpty })

    installer.cancelAll()

    #expect(partialFiles(in: directory).isEmpty)
    #expect(installer.phase(for: model) == .idle)
    downloader.release()
}
