import Foundation
import Testing
@testable import DesktopPetLocal

private final class ScriptedEngine: ChatEngine, @unchecked Sendable {
    private let events: [ChatEvent]
    private let failure: (any Error)?
    private(set) var requests: [ChatRequest] = []

    init(events: [ChatEvent] = [.completed], failure: (any Error)? = nil) {
        self.events = events
        self.failure = failure
    }

    func stream(_ request: ChatRequest) -> AsyncThrowingStream<ChatEvent, Error> {
        requests.append(request)
        let events = events
        let failure = failure
        return AsyncThrowingStream { continuation in
            for event in events { continuation.yield(event) }
            if let failure {
                continuation.finish(throwing: failure)
            } else {
                continuation.finish()
            }
        }
    }
}

private actor ScriptedServer: ServerRunning {
    nonisolated func stateStream() -> AsyncStream<LlamaServerState> {
        AsyncStream { $0.finish() }
    }

    func ensureRunning(model: InstalledModel) async throws -> URL {
        URL(string: "http://127.0.0.1:18080")!
    }

    func stop() async {}
}

private final class InMemoryStore: ConversationStoring, @unchecked Sendable {
    var conversations: [Conversation] = []
    private(set) var saveOrder: [String] = []

    func loadAll() throws -> [Conversation] {
        conversations.sorted { $0.updatedAt > $1.updatedAt }
    }

    func save(_ conversation: Conversation) throws {
        conversations.removeAll { $0.id == conversation.id }
        conversations.append(conversation)
        saveOrder.append(conversation.id)
    }

    func delete(id: String) throws {
        conversations.removeAll { $0.id == id }
    }
}

private final class InMemoryPreferences: AppPreferencesStoring, @unchecked Sendable {
    var value = AppPreferences()
    func load() -> AppPreferences { value }
    func save(_ preferences: AppPreferences) { value = preferences }
}

private func catalogEntry(contextLength: Int = 8192) -> ModelCatalogEntry {
    ModelCatalogEntry(
        id: "test-model",
        displayName: "Test",
        fileName: "test.gguf",
        url: URL(string: "https://example.com/test.gguf")!,
        sha256: String(repeating: "a", count: 64),
        byteCount: 1,
        contextLength: contextLength,
        minimumMemoryGB: 8
    )
}

@MainActor
private func makeSession(
    engine: ScriptedEngine = ScriptedEngine(),
    store: InMemoryStore = InMemoryStore(),
    preferences: InMemoryPreferences = InMemoryPreferences(),
    contextLength: Int = 8192
) throws -> ChatSession {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let modelStore = try ModelStore(modelsDirectory: directory)
    let entry = catalogEntry(contextLength: contextLength)
    try Data(repeating: 0, count: 1).write(to: modelStore.fileURL(for: entry))
    preferences.value.selectedModelID = entry.id
    return ChatSession(
        engine: engine,
        server: ScriptedServer(),
        store: store,
        modelStore: modelStore,
        catalog: [entry],
        preferencesStore: preferences
    )
}

@MainActor
@Test func sendPersistsUserMessageAndStreamsAssistantReply() async throws {
    let engine = ScriptedEngine(events: [.delta("Hel"), .delta("lo"), .completed])
    let store = InMemoryStore()
    let session = try makeSession(engine: engine, store: store)
    await session.load()
    session.composerText = "Hi there"

    await session.send()

    #expect(session.composerText.isEmpty)
    #expect(session.conversation.title == "Hi there")
    #expect(session.conversation.messages.map(\.role) == [.user, .assistant])
    #expect(session.conversation.messages.last?.text == "Hello")
    #expect(session.conversation.messages.last?.isFailed == false)
    #expect(store.conversations.first?.messages.last?.text == "Hello")
    #expect(engine.requests.count == 1)
    #expect(engine.requests.first?.messages.last?.content == "Hi there")
    #expect(session.presentation.phase == .ready)
    #expect(!session.isStreaming)
}

@MainActor
@Test func streamFailureMarksAssistantMessageFailed() async throws {
    struct EngineFailure: Error {}
    let engine = ScriptedEngine(events: [.delta("partial")], failure: EngineFailure())
    let session = try makeSession(engine: engine)
    await session.load()
    session.composerText = "Hi"

    await session.send()

    #expect(session.conversation.messages.last?.isFailed == true)
    #expect(session.conversation.messages.last?.text == "partial")
    #expect(session.availability == .ready)
    #expect(session.lastError != nil)
}

@MainActor
@Test func oversizeMessageRestoresComposerWithoutPersisting() async throws {
    let engine = ScriptedEngine()
    let store = InMemoryStore()
    let session = try makeSession(engine: engine, store: store, contextLength: 1100)
    await session.load()
    session.composerText = String(repeating: "x", count: 20_000)

    await session.send()

    #expect(session.composerText.count == 20_000)
    #expect(session.conversation.messages.isEmpty)
    #expect(engine.requests.isEmpty)
    #expect(store.conversations.allSatisfy { $0.messages.isEmpty })
    #expect(session.lastError == "Message is too long for this model's context.")
}

@MainActor
@Test func retryRemovesFailedReplyAndResendsUserTurn() async throws {
    struct EngineFailure: Error {}
    let engine = ScriptedEngine(events: [.delta("bad")], failure: EngineFailure())
    let session = try makeSession(engine: engine)
    await session.load()
    session.composerText = "Question"
    await session.send()
    #expect(session.conversation.messages.count == 2)
    #expect(engine.requests.count == 1)

    await session.retryLast()

    #expect(engine.requests.count == 2)
    #expect(engine.requests.last?.messages.filter { $0.role == "user" }.count == 1)
    #expect(session.conversation.messages.map(\.role) == [.user, .assistant])
    #expect(session.conversation.messages.last?.isFailed == true)
}
