import Combine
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

private final class MutableScriptEngine: ChatEngine, @unchecked Sendable {
    var events: [ChatEvent]
    var failure: (any Error)?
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

private final class GatedEngine: ChatEngine, @unchecked Sendable {
    private let stream: AsyncThrowingStream<ChatEvent, Error>
    private let continuation: AsyncThrowingStream<ChatEvent, Error>.Continuation

    init() {
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: ChatEvent.self)
        self.stream = stream
        self.continuation = continuation
    }

    func stream(_ request: ChatRequest) -> AsyncThrowingStream<ChatEvent, Error> {
        continuation.yield(.delta("partial"))
        return stream
    }

    func finish() {
        continuation.finish()
    }
}

private final class ControllableServer: ServerRunning, @unchecked Sendable {
    struct Unavailable: Error {}

    private let stream: AsyncStream<LlamaServerState>
    private let continuation: AsyncStream<LlamaServerState>.Continuation
    var isAvailable = true

    init() {
        let (stream, continuation) = AsyncStream.makeStream(of: LlamaServerState.self)
        self.stream = stream
        self.continuation = continuation
    }

    func stateStream() -> AsyncStream<LlamaServerState> { stream }

    func emit(_ state: LlamaServerState) {
        continuation.yield(state)
    }

    func finish() {
        continuation.finish()
    }

    func ensureRunning(model: InstalledModel) async throws -> URL {
        guard isAvailable else { throw Unavailable() }
        return URL(string: "http://127.0.0.1:18080")!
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
    engine: any ChatEngine = ScriptedEngine(),
    server: any ServerRunning = ScriptedServer(),
    store: InMemoryStore = InMemoryStore(),
    preferences: InMemoryPreferences = InMemoryPreferences(),
    contextLength: Int = 8192,
    preselectModel: Bool = true
) throws -> ChatSession {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let modelStore = try ModelStore(modelsDirectory: directory)
    let entry = catalogEntry(contextLength: contextLength)
    try Data(repeating: 0, count: 1).write(to: modelStore.fileURL(for: entry))
    if preselectModel {
        preferences.value.selectedModelID = entry.id
    }
    return ChatSession(
        engine: engine,
        server: server,
        store: store,
        modelStore: modelStore,
        catalog: [entry],
        preferencesStore: preferences
    )
}

@MainActor
private func waitUntil(
    _ condition: @MainActor () -> Bool,
    iterations: Int = 10_000
) async {
    for _ in 0..<iterations {
        if condition() { return }
        await Task.yield()
    }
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
@Test func streamFailurePresentsFailedPhase() async throws {
    struct EngineFailure: Error {}
    let engine = ScriptedEngine(events: [.delta("partial")], failure: EngineFailure())
    let session = try makeSession(engine: engine)
    await session.load()
    session.composerText = "Hi"

    await session.send()

    #expect(session.presentation.phase == .failed)
    #expect(session.conversation.messages.last?.isFailed == true)
    #expect(session.availability == .ready)
    #expect(session.canSend)
}

@MainActor
@Test func switchingConversationClearsFailedPresentation() async throws {
    struct EngineFailure: Error {}
    let engine = ScriptedEngine(events: [.delta("partial")], failure: EngineFailure())
    let store = InMemoryStore()
    let session = try makeSession(engine: engine, store: store)
    await session.load()
    session.composerText = "Hi"
    await session.send()
    #expect(session.presentation.phase == .failed)

    let second = Conversation(
        title: "Second",
        messages: [ChatMessage(role: .user, text: "Other thread")]
    )
    store.conversations.append(second)

    session.selectConversation(id: second.id)

    #expect(session.conversation.id == second.id)
    #expect(session.presentation.phase == .ready)
    #expect(session.lastError == nil)
    #expect(store.conversations.first { $0.id == second.id }?.messages == second.messages)
}

@MainActor
@Test func retryAfterFailureReturnsToWorkingThenReady() async throws {
    struct EngineFailure: Error {}
    let engine = MutableScriptEngine(events: [.delta("partial")], failure: EngineFailure())
    let session = try makeSession(engine: engine)
    await session.load()

    var phases: [LocalChatPresentation.Phase] = []
    let cancellable = session.$presentation.sink { phases.append($0.phase) }
    session.composerText = "Question"

    await session.send()
    #expect(session.presentation.phase == .failed)

    engine.events = [.delta("good"), .completed]
    engine.failure = nil
    await session.retryLast()
    withExtendedLifetime(cancellable) {}

    #expect(phases.contains(.working))
    #expect(session.presentation.phase == .ready)
    #expect(session.conversation.messages.last?.text == "good")
    #expect(session.conversation.messages.last?.isFailed == false)
    #expect(engine.requests.count == 2)
}

@MainActor
@Test func failedTurnEmitsTurnFailedEvent() async throws {
    struct EngineFailure: Error {}
    let engine = ScriptedEngine(events: [.delta("partial")], failure: EngineFailure())
    let session = try makeSession(engine: engine)
    await session.load()

    var events: [CharacterEventKind] = []
    let adapter = LocalCharacterAdapter(
        onSnapshot: { _ in },
        onEvent: { events.append($0.kind) }
    )
    adapter.hydrate(presentation: session.presentation, configuration: .default)
    let cancellable = session.$presentation.sink { presentation in
        adapter.update(presentation: presentation, configuration: .default)
    }

    session.composerText = "Hi"
    await session.send()
    withExtendedLifetime(cancellable) {}

    #expect(session.presentation.phase == .failed)
    #expect(events == [.turnFailed])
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

@MainActor
@Test func stopFinalizesPartialWithoutDuplication() async throws {
    let engine = GatedEngine()
    let store = InMemoryStore()
    let session = try makeSession(engine: engine, store: store)
    await session.load()
    session.composerText = "Question"

    let sendTask = Task { await session.send() }
    await waitUntil { session.conversation.messages.count == 2 }
    #expect(session.conversation.messages.last?.text == "partial")

    session.stop()
    engine.finish()
    await sendTask.value

    #expect(session.conversation.messages.map(\.role) == [.user, .assistant])
    #expect(session.conversation.messages.last?.text == "partial")
    #expect(session.conversation.messages.last?.isFailed == false)
    #expect(store.conversations.first?.messages.map(\.role) == [.user, .assistant])
    #expect(store.conversations.first?.messages.last?.text == "partial")
}

@MainActor
@Test func serverStateTransitionsUpdateAvailability() async throws {
    let server = ControllableServer()
    let session = try makeSession(server: server)
    await session.load()
    #expect(session.availability == .ready)

    server.emit(.starting)
    await waitUntil { session.availability == .connecting }
    #expect(session.availability == .connecting)

    let baseURL = URL(string: "http://127.0.0.1:19090")!
    server.emit(.ready(baseURL: baseURL, contextLength: 4096))
    await waitUntil { session.availability == .ready }
    #expect(session.availability == .ready)

    server.emit(.failed("boom"))
    await waitUntil { session.availability == .failed("boom") }
    #expect(session.availability == .failed("boom"))
    #expect(session.lastError == "boom")
    server.finish()
}

@MainActor
@Test func retryPersistsRemovalWhenResendCannotStart() async throws {
    struct EngineFailure: Error {}
    let engine = ScriptedEngine(events: [.delta("bad")], failure: EngineFailure())
    let server = ControllableServer()
    let store = InMemoryStore()
    let session = try makeSession(engine: engine, server: server, store: store)
    await session.load()
    session.composerText = "Question"
    await session.send()
    #expect(session.conversation.messages.count == 2)

    server.isAvailable = false
    server.emit(.failed("offline"))
    await waitUntil { session.availability == .failed("offline") }

    await session.retryLast()

    #expect(session.composerText == "Question")
    #expect(session.conversation.messages.isEmpty)
    #expect(store.conversations.allSatisfy { $0.messages.isEmpty })
    server.finish()
}

@MainActor
@Test func sessionDeallocatesWhileServerStateStreamIsOpen() async throws {
    let server = ControllableServer()
    var session: ChatSession? = try makeSession(server: server)
    weak var weakSession = session
    await session?.load()
    for _ in 0..<10 { await Task.yield() }

    session = nil
    for _ in 0..<100 where weakSession != nil { await Task.yield() }

    #expect(weakSession == nil)
    server.finish()
}

@MainActor
@Test func preferencesStoreRemovesNilKeysAndDefaultsKeepReplyVisibleTrue() throws {
    let suiteName = "DesktopPetLocalTests.AppPreferences.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let store = UserDefaultsAppPreferencesStore(defaults: defaults)
    store.save(AppPreferences())

    #expect(defaults.object(forKey: "local.selectedModelID") == nil)
    #expect(defaults.object(forKey: "local.selectedConversationID") == nil)

    let freshStore = UserDefaultsAppPreferencesStore(defaults: defaults)
    #expect(freshStore.load().keepsLatestReplyVisible == true)
}

@Test func visibleReplyStripsClosedThinkingBlock() {
    #expect(ChatSession.visibleReply(from: "<think>\n\n</think>\n\nHello!") == "Hello!")
}

@Test func visibleReplyHidesUnclosedThinkingWhileStreaming() {
    #expect(ChatSession.visibleReply(from: "<think>still reasoning") == "")
}

@Test func visibleReplyLeavesPlainTextAlone() {
    #expect(ChatSession.visibleReply(from: "Hello there") == "Hello there")
}

@Test func visibleReplyFallsBackToRawWhenThinkingNeverCloses() {
    #expect(
        ChatSession.visibleReply(from: "<think>reasoning<", fallbackToRaw: true)
            == "reasoning<"
    )
}

@MainActor
@Test func loadSelectsFirstInstalledModelWhenNoneSelected() async throws {
    let preferences = InMemoryPreferences()
    let session = try makeSession(preferences: preferences, preselectModel: false)
    await session.load()
    #expect(session.selectedModelID == "test-model")
    #expect(preferences.value.selectedModelID == "test-model")
}
