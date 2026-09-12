import Combine
import Foundation

enum ChatAvailability: Equatable, Sendable {
    case needsModel
    case connecting
    case ready
    case failed(String)
}

struct LocalChatPresentation: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case needsModel
        case connecting
        case ready
        case working
        case streaming
        case failed
    }

    var conversationID: String?
    var phase: Phase
    var errorMessage: String?
}

@MainActor
final class ChatSession: ObservableObject {
    @Published var composerText = ""
    @Published private(set) var conversations: [ConversationSummary] = []
    @Published private(set) var conversation = Conversation()
    @Published private(set) var availability: ChatAvailability = .needsModel
    @Published private(set) var isStreaming = false
    @Published private(set) var lastError: String?
    @Published private(set) var selectedModelID: String?
    @Published private(set) var keepsLatestReplyVisible = true
    @Published private(set) var presentation = LocalChatPresentation(
        conversationID: nil,
        phase: .needsModel
    )

    let catalog: [ModelCatalogEntry]

    private let engine: any ChatEngine
    private let server: any ServerRunning
    private let store: any ConversationStoring
    private let modelStore: ModelStore
    private let preferencesStore: any AppPreferencesStoring

    private var preferences = AppPreferences()
    private var serverBaseURL: URL?
    private var streamTask: Task<Void, Never>?
    private var serverObservationTask: Task<Void, Never>?
    private var isSubmitting = false
    private var lastTurnFailed = false

    var canSend: Bool {
        availability == .ready && streamTask == nil && !isSubmitting
    }

    init(
        engine: any ChatEngine,
        server: any ServerRunning,
        store: any ConversationStoring,
        modelStore: ModelStore,
        catalog: [ModelCatalogEntry],
        preferencesStore: any AppPreferencesStoring
    ) {
        self.engine = engine
        self.server = server
        self.store = store
        self.modelStore = modelStore
        self.catalog = catalog
        self.preferencesStore = preferencesStore
    }

    func load() async {
        preferences = preferencesStore.load()
        keepsLatestReplyVisible = preferences.keepsLatestReplyVisible
        selectedModelID = preferences.selectedModelID
        if selectedModelID == nil,
           let installed = catalog.first(where: { modelStore.isInstalled($0) }) {
            selectedModelID = installed.id
            preferences.selectedModelID = installed.id
        }

        let stored = (try? store.loadAll()) ?? []
        conversations = stored.map(Self.summary)
        if let selected = preferences.selectedConversationID,
           let match = stored.first(where: { $0.id == selected }) {
            conversation = match
        } else if let newest = stored.first {
            conversation = newest
        } else {
            conversation = Conversation()
            try? store.save(conversation)
        }
        preferences.selectedConversationID = conversation.id
        preferencesStore.save(preferences)
        refreshConversationList()

        observeServer()
        await startServerIfPossible()
        updatePresentation()
    }

    func send() async {
        let text = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, canSend else { return }
        composerText = ""
        await submit(text)
    }

    func stop() {
        streamTask?.cancel()
    }

    func retryLast() async {
        guard streamTask == nil, !isSubmitting else { return }
        if let last = conversation.messages.last, last.role == .assistant {
            conversation.messages.removeLast()
        }
        guard let lastUser = conversation.messages.last, lastUser.role == .user else {
            persist()
            updatePresentation()
            return
        }
        conversation.messages.removeLast()
        persist()
        await submit(lastUser.text)
    }

    func newConversation() {
        guard streamTask == nil else { return }
        lastError = nil
        lastTurnFailed = false
        conversation = Conversation()
        persist()
        updatePresentation()
    }

    func selectConversation(id: String) {
        guard streamTask == nil,
              let selected = (try? store.loadAll())?.first(where: { $0.id == id })
        else { return }
        lastError = nil
        lastTurnFailed = false
        conversation = selected
        preferences.selectedConversationID = id
        preferencesStore.save(preferences)
        updatePresentation()
    }

    func deleteCurrentConversation() {
        guard streamTask == nil else { return }
        try? store.delete(id: conversation.id)
        refreshConversationList()
        if let newest = (try? store.loadAll())?.first {
            conversation = newest
        } else {
            conversation = Conversation()
            try? store.save(conversation)
            refreshConversationList()
        }
        preferences.selectedConversationID = conversation.id
        preferencesStore.save(preferences)
        updatePresentation()
    }

    func selectModel(id: String) {
        guard streamTask == nil else { return }
        lastError = nil
        lastTurnFailed = false
        preferences.selectedModelID = id
        selectedModelID = id
        preferencesStore.save(preferences)
        guard installedModel(id: id) != nil else {
            availability = .needsModel
            updatePresentation()
            return
        }
        serverBaseURL = nil
        Task { [weak self] in
            guard let self else { return }
            await self.server.stop()
            await self.startServerIfPossible()
            self.updatePresentation()
        }
    }

    func setKeepsLatestReplyVisible(_ enabled: Bool) {
        guard keepsLatestReplyVisible != enabled else { return }
        keepsLatestReplyVisible = enabled
        preferences.keepsLatestReplyVisible = enabled
        preferencesStore.save(preferences)
    }

    func clearError() {
        lastError = nil
        lastTurnFailed = false
        updatePresentation()
    }

    func restartServer() {
        lastError = nil
        lastTurnFailed = false
        Task { [weak self] in
            guard let self else { return }
            await self.server.stop()
            await self.startServerIfPossible()
            self.updatePresentation()
        }
    }

    func stopServer() {
        Task { [weak self] in
            guard let self else { return }
            await self.server.stop()
            self.serverBaseURL = nil
            self.availability = self.selectedModelID == nil
                ? .needsModel
                : .failed("Server stopped.")
            self.updatePresentation()
        }
    }

    func shutdown() async {
        streamTask?.cancel()
        streamTask = nil
        serverObservationTask?.cancel()
        await server.stop()
    }

    private func submit(_ text: String) async {
        isSubmitting = true
        defer { isSubmitting = false }
        lastError = nil
        lastTurnFailed = false
        guard let model = selectedInstalledModel() else {
            composerText = text
            lastError = "The model server is not ready."
            updatePresentation()
            return
        }
        let baseURL: URL
        if let cached = serverBaseURL {
            baseURL = cached
        } else if let started = try? await server.ensureRunning(model: model) {
            baseURL = started
        } else {
            composerText = text
            lastError = "The model server is not ready."
            updatePresentation()
            return
        }
        serverBaseURL = baseURL

        let prospect = conversation.messages + [ChatMessage(role: .user, text: text)]
        let wireMessages: [WireMessage]
        do {
            wireMessages = try ChatContext.wireMessages(
                systemPrompt: OpenAIChatEngine.systemPrompt,
                history: prospect,
                contextLength: model.entry.contextLength
            )
        } catch {
            composerText = text
            lastError = "Message is too long for this model's context."
            updatePresentation()
            return
        }

        conversation.messages.append(ChatMessage(role: .user, text: text))
        if conversation.title == Conversation.untitled {
            conversation.title = Conversation.title(from: text)
        }
        conversation.updatedAt = Date()
        persist()
        updatePresentation(phaseOverride: .working)

        let request = ChatRequest(
            baseURL: baseURL,
            model: model.entry.id,
            messages: wireMessages
        )
        streamTask = Task { [weak self] in
            guard let self else { return }
            await self.streamResponse(request)
        }
        await streamTask?.value
        streamTask = nil
        updatePresentation()
    }

    private func streamResponse(_ request: ChatRequest) async {
        let assistantID = UUID()
        var started = false
        var text = ""
        do {
            for try await event in engine.stream(request) {
                try Task.checkCancellation()
                switch event {
                case .delta(let delta):
                    if !started {
                        started = true
                        conversation.messages.append(
                            ChatMessage(id: assistantID, role: .assistant, text: "")
                        )
                        updatePresentation(phaseOverride: .streaming)
                    }
                    text += delta
                    if let index = conversation.messages.lastIndex(where: { $0.id == assistantID }) {
                        conversation.messages[index].text = Self.visibleReply(from: text)
                    }
                case .completed:
                    break
                }
            }
        } catch is CancellationError {
            if started { finalizeAssistant(id: assistantID, failed: false) }
        } catch {
            if started {
                finalizeAssistant(id: assistantID, failed: true)
            }
            lastError = error.localizedDescription
            lastTurnFailed = true
        }
        if started,
           let index = conversation.messages.lastIndex(where: { $0.id == assistantID }),
           conversation.messages[index].text.isEmpty {
            conversation.messages[index].text = Self.visibleReply(
                from: text,
                fallbackToRaw: true
            )
        }
        conversation.updatedAt = Date()
        persist()
    }

    nonisolated static let thinkingOpenTag = "<think>"
    nonisolated static let thinkingCloseTag = "</" + "think>"

    nonisolated static func visibleReply(from raw: String, fallbackToRaw: Bool = false) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(thinkingOpenTag) else { return raw }
        guard let range = trimmed.range(of: thinkingCloseTag) else {
            return fallbackToRaw
                ? trimmed.replacingOccurrences(of: thinkingOpenTag, with: "")
                : ""
        }
        return String(trimmed[range.upperBound...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func finalizeAssistant(id: UUID, failed: Bool) {
        guard let index = conversation.messages.lastIndex(where: { $0.id == id }) else { return }
        conversation.messages[index].isFailed = failed
    }

    private func persist() {
        do {
            try store.save(conversation)
        } catch {
            lastError = error.localizedDescription
        }
        refreshConversationList()
        preferences.selectedConversationID = conversation.id
        preferencesStore.save(preferences)
    }

    private func refreshConversationList() {
        conversations = ((try? store.loadAll()) ?? []).map(Self.summary)
    }

    private static func summary(_ conversation: Conversation) -> ConversationSummary {
        ConversationSummary(
            id: conversation.id,
            title: conversation.title,
            updatedAt: conversation.updatedAt
        )
    }

    private func observeServer() {
        serverObservationTask?.cancel()
        serverObservationTask = Task { [weak self] in
            guard let server = self?.server else { return }
            let states = await server.stateStream()
            for await state in states {
                guard !Task.isCancelled, let self else { return }
                self.apply(serverState: state)
            }
        }
    }

    private func apply(serverState: LlamaServerState) {
        switch serverState {
        case .stopped:
            serverBaseURL = nil
            if selectedModelID == nil { availability = .needsModel }
        case .starting, .stopping:
            availability = .connecting
        case .ready(let baseURL, _):
            serverBaseURL = baseURL
            availability = .ready
        case .failed(let message):
            serverBaseURL = nil
            availability = .failed(message)
            lastError = message
        }
        updatePresentation()
    }

    private func startServerIfPossible() async {
        guard
            let selectedModelID,
            let model = installedModel(id: selectedModelID)
        else {
            availability = .needsModel
            return
        }
        availability = .connecting
        do {
            serverBaseURL = try await server.ensureRunning(model: model)
            availability = .ready
        } catch {
            if case .failed = availability { return }
            availability = .failed(error.localizedDescription)
            lastError = error.localizedDescription
        }
    }

    private func selectedInstalledModel() -> InstalledModel? {
        guard let selectedModelID else { return nil }
        return installedModel(id: selectedModelID)
    }

    private func installedModel(id: String) -> InstalledModel? {
        guard
            let entry = catalog.first(where: { $0.id == id }),
            modelStore.isInstalled(entry)
        else { return nil }
        return InstalledModel(entry: entry, fileURL: modelStore.fileURL(for: entry))
    }

    private func updatePresentation(phaseOverride: LocalChatPresentation.Phase? = nil) {
        let phase: LocalChatPresentation.Phase
        if let phaseOverride {
            phase = phaseOverride
        } else if case .failed = availability {
            phase = .failed
        } else if streamTask != nil {
            phase = isStreaming ? .streaming : .working
        } else {
            switch availability {
            case .needsModel: phase = .needsModel
            case .connecting: phase = .connecting
            case .ready: phase = lastTurnFailed ? .failed : .ready
            case .failed: phase = .failed
            }
        }
        isStreaming = phase == .streaming
        presentation = LocalChatPresentation(
            conversationID: conversation.id,
            phase: phase,
            errorMessage: lastError
        )
    }
}
