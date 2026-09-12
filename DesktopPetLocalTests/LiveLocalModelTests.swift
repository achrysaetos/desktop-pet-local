import Foundation
import Testing
@testable import DesktopPetLocal

private let liveTestsEnabled =
    ProcessInfo.processInfo.environment["DESKTOPPET_LIVE_MODEL_TESTS"] == "1"

private enum LiveModelEnvironment {
    static var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    static var serverURL: URL {
        if let override = ProcessInfo.processInfo.environment["DESKTOPPET_LLAMA_SERVER"] {
            return URL(fileURLWithPath: override)
        }
        return repositoryRoot.appending(path: "Vendor/llama/llama-server")
    }

    static var modelURL: URL {
        if let override = ProcessInfo.processInfo.environment["DESKTOPPET_LOCAL_MODEL"] {
            return URL(fileURLWithPath: override)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appending(
                path: "Library/Application Support/DesktopPetLocal/Models/qwen3.5-abliterated-4b.gguf"
            )
    }

    static var isAvailable: Bool {
        FileManager.default.isExecutableFile(atPath: serverURL.path)
            && FileManager.default.fileExists(atPath: modelURL.path)
    }
}

private final class LivePreferences: AppPreferencesStoring, @unchecked Sendable {
    var value = AppPreferences()

    func load() -> AppPreferences { value }
    func save(_ preferences: AppPreferences) { value = preferences }
}

@MainActor
@Test(.enabled(if: liveTestsEnabled && LiveModelEnvironment.isAvailable))
func liveLocalModelAnswersTwoTurnsAndPersists() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }

    let catalog = try ModelCatalog.load()
    let entry = try #require(
        catalog.first(where: { $0.id == "qwen3.5-abliterated-4b" }),
        "local model catalog entry missing"
    )
    let modelStore = try ModelStore(modelsDirectory: root.appending(path: "Models"))
    try FileManager.default.linkItem(
        at: LiveModelEnvironment.modelURL,
        to: modelStore.fileURL(for: entry)
    )
    #expect(modelStore.isInstalled(entry))

    let server = LlamaServer(configuration: LlamaServer.Configuration(
        executableURL: LiveModelEnvironment.serverURL,
        pidFileURL: root.appending(path: "server.pid"),
        readinessTimeout: .seconds(180),
        pollInterval: .milliseconds(250),
        terminationGrace: .seconds(2),
        launchAttempts: 1
    ))
    let store = try FileConversationStore(directory: root.appending(path: "conversations"))
    let session = ChatSession(
        engine: OpenAIChatEngine(transport: URLSessionChatTransport()),
        server: server,
        store: store,
        modelStore: modelStore,
        catalog: catalog,
        preferencesStore: LivePreferences()
    )

    await session.load()
    #expect(session.selectedModelID == entry.id)
    #expect(session.availability == .ready)

    session.composerText = "Reply with exactly: first reply"
    await session.send()
    let first = try #require(session.conversation.messages.last)
    #expect(first.role == .assistant)
    #expect(first.isFailed == false)
    #expect(!first.text.isEmpty)
    #expect(!first.text.lowercased().contains("think"))
    print("TURN 1 RESPONSE: \(first.text)")

    session.composerText = "Reply with exactly: second reply"
    await session.send()
    let second = try #require(session.conversation.messages.last)
    #expect(second.role == .assistant)
    #expect(second.isFailed == false)
    #expect(!second.text.isEmpty)
    #expect(!second.text.lowercased().contains("think"))
    print("TURN 2 RESPONSE: \(second.text)")

    #expect(session.conversation.messages.count == 4)
    #expect(session.conversation.title == "Reply with exactly: first reply")

    let reloaded = try store.loadAll()
    #expect(reloaded.first?.messages.count == 4)
    #expect(reloaded.first?.messages[1].text == first.text)
    #expect(reloaded.first?.messages[3].text == second.text)

    await session.shutdown()
    var finalState: LlamaServerState?
    for await state in await server.stateStream() {
        finalState = state
        break
    }
    #expect(finalState == .stopped)
}
