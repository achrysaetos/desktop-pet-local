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
        #expect(model.url.scheme == "https")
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
    try await Task.sleep(for: .milliseconds(100))

    #expect(installer.phases[model.id] == .idle)
    #expect(store.isInstalled(model))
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
    try await Task.sleep(for: .milliseconds(100))

    if case .failed = installer.phases[model.id] {} else {
        Issue.record("expected failed phase, got \(String(describing: installer.phases[model.id]))")
    }
    #expect(!store.isInstalled(model))
    #expect(!FileManager.default.fileExists(atPath: directory.appending(path: "\(model.id).partial").path))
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
    try await Task.sleep(for: .milliseconds(100))

    if case .failed = installer.phases[model.id] {} else {
        Issue.record("expected failed phase, got \(String(describing: installer.phases[model.id]))")
    }
    #expect(!store.isInstalled(model))
}
