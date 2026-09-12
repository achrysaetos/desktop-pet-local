import Combine
import Foundation

protocol CodexServing: LiveVoiceRemoteServing, Sendable {
    func connect(
        eventHandler: @escaping @Sendable (CodexEvent) async -> Void
    ) async throws -> ConnectionInfo
    func listRecentThreads(cwd: String, limit: Int) async throws -> [ThreadSummary]
    func listModels() async throws -> [ModelOption]
    func startThread(cwd: String) async throws -> ThreadInfo
    func resumeThread(threadId: String, cwd: String) async throws -> ThreadInfo
    func unsubscribeThread(threadId: String) async throws
    func startTurn(
        threadId: String,
        text: String,
        overrides: TurnOverrides
    ) async throws -> TurnInfo
    func steerTurn(threadId: String, expectedTurnId: String, text: String) async throws
    func interrupt(threadId: String, turnId: String) async throws
    func respond(requestId: RPCID, result: JSONValue) async throws
    func disconnect() async
}

extension CodexAppServer: CodexServing {}

enum PetConnectionState: Equatable, Sendable {
    case disconnected
    case connecting
    case connected
    case failed(String)
}

struct ApprovalDetail: Identifiable, Equatable, Sendable {
    let label: String
    let value: String

    var id: String { label }
}

private struct FileChangeDisplayContext {
    let text: String
    let byteCount: Int
}

@MainActor
final class PetSession: ObservableObject {
    typealias ServiceFactory = @Sendable () -> any CodexServing

    static let responseTextByteLimit = 2 * 1024 * 1024
    static let responseTruncationMarker = "\n\n[Response truncated.]"
    private static let fileChangeContextCountLimit = 32
    private static let fileChangeContextByteLimit = 8 * 1024 * 1024
    private static let selectionEventBufferLimit = 128

    @Published var composerText = ""
    @Published private(set) var connectionState: PetConnectionState = .disconnected
    @Published private(set) var connectionInfo: ConnectionInfo?
    @Published private(set) var threadInfo: ThreadInfo?
    @Published private(set) var selectedFolderPath: String?
    @Published private(set) var recentThreads: [ThreadSummary] = []
    @Published private(set) var modelOptions: [ModelOption] = []
    @Published private(set) var discoveryWarning: String?
    @Published private(set) var isSwitchingThread = false
    @Published private(set) var effectiveModel: String?
    @Published private(set) var effectiveReviewer: ApprovalsReviewer?
    @Published private(set) var pendingOverrides = TurnOverrides.inherited
    @Published private(set) var petOwnedTurnID: String?
    @Published private(set) var isSubmittingInput = false
    @Published private(set) var activeTurnID: String?
    @Published private(set) var isTurnActive = false
    @Published private(set) var responseText = ""
    @Published private(set) var pendingRequests: [PendingServerRequest] = []
    @Published private(set) var respondingRequestIDs: Set<RPCID> = []
    @Published private(set) var lastError: String?
    @Published private(set) var operationalError: String?
    @Published private(set) var turnStatus: TurnStatus?
    @Published private(set) var keepsLatestReplyVisible: Bool
    @Published private(set) var presentationState = PetPresentationState.offline

    let liveVoice: LiveVoiceCoordinator

    private let serviceFactory: ServiceFactory
    private let preferencesStore: any PetPreferencesStoring

    private var service: (any CodexServing)?
    private var autoResolutionTasks: [RPCID: Task<Void, Never>] = [:]
    private var responseTextByteCount = 0
    private var responseWasTruncated = false
    private var fileChangeContexts: [String: FileChangeDisplayContext] = [:]
    private var fileChangeContextByteCount = 0
    private var startingTurnID: String?
    private var retiredTurnID: String?
    private var provisionalTurnEvents: [CodexEvent] = []
    private var bufferedSelectionEvents: [CodexEvent] = []
    private var selectionGeneration = 0
    private var serviceCallbackGeneration: UInt64 = 0
    private var connectionTransitionGeneration: UInt64?
    private var preferences: PetPreferences
    private var responseRevision: UInt64 = 0
    private var activeToolItemIDs: Set<String> = []

    init(
        serviceFactory: @escaping ServiceFactory,
        preferencesStore: any PetPreferencesStoring,
        cwd: String? = nil,
        liveVoice: LiveVoiceCoordinator? = nil
    ) {
        self.serviceFactory = serviceFactory
        self.preferencesStore = preferencesStore
        self.liveVoice = liveVoice ?? .live()
        preferences = preferencesStore.load()
        if preferences.selectedFolderPath == nil, let cwd, !cwd.isEmpty {
            preferences.selectedFolderPath = cwd
        }
        selectedFolderPath = preferences.selectedFolderPath
        keepsLatestReplyVisible = preferences.keepsLatestReplyVisible
        publishPresentationState()
    }

    convenience init() {
        self.init(
            serviceFactory: { CodexAppServer.live() },
            preferencesStore: UserDefaultsPetPreferencesStore()
        )
    }

    var needsVoiceDisclosure: Bool {
        preferences.voiceDisclosureID != LiveVoiceDisclosure.currentID
    }

    var voiceStartEligibility: VoiceStartEligibility {
        guard connectionState == .connected, service != nil else {
            return .unavailable(.notConnected)
        }
        guard let availability = connectionInfo?.liveVoiceAvailability else {
            return .unavailable(.notConnected)
        }
        if case let .unavailable(reason) = availability {
            return .unavailable(reason)
        }
        guard let threadID = threadInfo?.id, !threadID.isEmpty else {
            return .blocked("Choose a task before starting Live Voice.")
        }
        guard !isSwitchingThread else {
            return .blocked(
                "Wait for the task switch to finish before starting Live Voice."
            )
        }
        guard !isSubmittingInput else {
            return .blocked(
                "Wait for Desktop Pet to finish preparing before starting Live Voice."
            )
        }
        guard !isTurnActive else {
            return .blocked(
                "Wait for the active task to finish before starting Live Voice."
            )
        }
        guard !liveVoice.retainsRemoteOwnership else {
            return .blocked("Live Voice is stopping.")
        }

        switch liveVoice.state {
        case let .unavailable(reason):
            return .unavailable(reason)
        case .idle:
            return .eligible(threadID: threadID)
        case let .failed(failure):
            return failure.retryGate == .allowed
                ? .eligible(threadID: threadID)
                : .blocked(
                    "Reconnect to Codex before starting Live Voice again."
                )
        case .stopping:
            return .blocked("Live Voice is stopping.")
        case .requestingPermission, .connecting, .listening, .speaking:
            return .blocked("Live Voice is already active.")
        }
    }

    func acceptVoiceDisclosure() {
        preferences.voiceDisclosureID = LiveVoiceDisclosure.currentID
        preferencesStore.save(preferences)
    }

    @discardableResult
    func startVoice() -> Bool {
        guard !needsVoiceDisclosure else { return false }
        guard
            case let .eligible(threadID) = voiceStartEligibility,
            let service
        else { return false }
        return liveVoice.start(
            threadID: threadID,
            remote: service
        )
    }

    func endVoice() {
        liveVoice.end(reason: .user)
    }

    func toggleVoiceMute() {
        _ = liveVoice.toggleMute()
    }

    func connect() async {
        guard
            connectionTransitionGeneration == nil,
            connectionState != .connecting,
            !isSwitchingThread
        else { return }
        let transactionGeneration = advanceServiceCallbackGeneration()
        connectionTransitionGeneration = transactionGeneration
        connectionState = .connecting
        publishPresentationState()
        liveVoice.end(reason: .reconnect)
        await liveVoice.waitForLocalMediaStop()
        guard isCurrentConnectionTransition(transactionGeneration) else { return }
        await Task.yield()
        guard isCurrentConnectionTransition(transactionGeneration) else { return }
        selectionGeneration &+= 1
        let selectionSnapshot = selectionGeneration
        bufferedSelectionEvents = []
        connectionInfo = nil
        lastError = nil
        operationalError = nil
        discoveryWarning = nil
        recentThreads = []
        modelOptions = []
        threadInfo = nil
        selectedFolderPath = nil
        effectiveModel = nil
        effectiveReviewer = nil
        pendingOverrides = .inherited
        petOwnedTurnID = nil
        startingTurnID = nil
        retiredTurnID = nil
        provisionalTurnEvents = []
        bufferedSelectionEvents = []
        isSubmittingInput = false
        activeTurnID = nil
        isTurnActive = false
        turnStatus = nil
        activeToolItemIDs.removeAll()
        clearPendingRequests()
        clearFileChangeContexts()
        publishPresentationState()
        if let service {
            await service.disconnect()
            guard isCurrentConnectionTransition(transactionGeneration) else { return }
        }
        liveVoice.connectionDidReset(
            availability: .unavailable(.notConnected)
        )

        guard isCurrentConnectionTransition(transactionGeneration) else { return }
        let newService = serviceFactory()
        service = newService

        do {
            let connectedInfo = try await newService.connect { [weak self] event in
                await self?.receive(
                    event,
                    serviceCallbackGeneration: transactionGeneration
                )
            }
            guard isCurrentConnectionTransition(transactionGeneration) else {
                await newService.disconnect()
                return
            }
            connectionInfo = connectedInfo
            liveVoice.connectionDidReset(
                availability: connectedInfo.liveVoiceAvailability
            )

            guard let folder = Self.normalizedDirectory(preferences.selectedFolderPath) else {
                if preferences.selectedFolderPath != nil || preferences.threadID != nil {
                    preferences.selectedFolderPath = nil
                    preferences.threadID = nil
                    preferencesStore.save(preferences)
                }
                guard isCurrentConnectionTransition(transactionGeneration) else {
                    await newService.disconnect()
                    return
                }
                connectionState = .connected
                connectionTransitionGeneration = nil
                bufferedSelectionEvents = []
                publishPresentationState()
                await refreshModels(using: newService, generation: selectionSnapshot)
                return
            }

            selectedFolderPath = folder
            let loaded: ThreadInfo
            if let savedThreadID = preferences.threadID, !savedThreadID.isEmpty {
                do {
                    loaded = try await newService.resumeThread(
                        threadId: savedThreadID,
                        cwd: folder
                    )
                    guard isCurrentConnectionTransition(transactionGeneration) else {
                        await newService.disconnect()
                        return
                    }
                } catch {
                    guard isCurrentConnectionTransition(transactionGeneration) else {
                        await newService.disconnect()
                        return
                    }
                    guard Self.isUnavailableResume(error) else { throw error }
                    loaded = try await newService.startThread(cwd: folder)
                    guard isCurrentConnectionTransition(transactionGeneration) else {
                        await newService.disconnect()
                        return
                    }
                }
            } else {
                loaded = try await newService.startThread(cwd: folder)
                guard isCurrentConnectionTransition(transactionGeneration) else {
                    await newService.disconnect()
                    return
                }
            }
            guard isCurrentConnectionTransition(transactionGeneration) else {
                await newService.disconnect()
                return
            }
            let generation = commitSelection(folder: folder, thread: loaded)
            connectionState = .connected
            connectionTransitionGeneration = nil
            publishPresentationState()
            await refreshDiscovery(using: newService, cwd: folder, generation: generation)
        } catch {
            guard isCurrentConnectionTransition(transactionGeneration) else {
                await newService.disconnect()
                return
            }
            let failureGeneration = advanceServiceCallbackGeneration()
            connectionTransitionGeneration = failureGeneration
            await newService.disconnect()
            guard isCurrentConnectionTransition(failureGeneration) else { return }
            bufferedSelectionEvents = []
            connectionState = .failed(error.localizedDescription)
            lastError = error.localizedDescription
            connectionInfo = nil
            threadInfo = nil
            effectiveModel = nil
            effectiveReviewer = nil
            pendingOverrides = .inherited
            liveVoice.connectionDidReset(
                availability: .unavailable(.notConnected)
            )
            service = nil
            connectionTransitionGeneration = nil
            publishPresentationState()
        }
    }

    func reconnect() async {
        guard !isSwitchingThread, !isSubmittingInput else { return }
        // Deliberately does not retain or resend the interrupted prompt.
        isTurnActive = false
        activeTurnID = nil
        petOwnedTurnID = nil
        startingTurnID = nil
        retiredTurnID = nil
        provisionalTurnEvents = []
        bufferedSelectionEvents = []
        isSubmittingInput = false
        turnStatus = nil
        activeToolItemIDs.removeAll()
        publishPresentationState()
        await connect()
    }

    func shutdown() async {
        let shutdownGeneration = advanceServiceCallbackGeneration()
        connectionTransitionGeneration = shutdownGeneration
        selectionGeneration &+= 1
        liveVoice.end(reason: .applicationTermination)
        await liveVoice.waitForLocalMediaStop()
        guard isCurrentConnectionTransition(shutdownGeneration) else { return }
        await Task.yield()
        guard isCurrentConnectionTransition(shutdownGeneration) else { return }
        bufferedSelectionEvents = []
        clearPendingRequests()
        clearFileChangeContexts()
        if let service {
            await service.disconnect()
            guard isCurrentConnectionTransition(shutdownGeneration) else { return }
        }
        liveVoice.connectionDidReset(
            availability: .unavailable(.notConnected)
        )
        await liveVoice.waitForTerminalHostDisposal()
        guard isCurrentConnectionTransition(shutdownGeneration) else { return }
        service = nil
        connectionState = .disconnected
        connectionInfo = nil
        threadInfo = nil
        effectiveModel = nil
        effectiveReviewer = nil
        pendingOverrides = .inherited
        isTurnActive = false
        activeTurnID = nil
        petOwnedTurnID = nil
        startingTurnID = nil
        retiredTurnID = nil
        provisionalTurnEvents = []
        isSubmittingInput = false
        turnStatus = nil
        activeToolItemIDs.removeAll()
        connectionTransitionGeneration = nil
        publishPresentationState()
    }

    @discardableResult
    func send() async -> Bool {
        guard
            connectionState == .connected,
            !isTurnActive,
            !isSwitchingThread,
            !isSubmittingInput,
            !liveVoice.presentation.blocksTyping,
            let service,
            let threadID = threadInfo?.id
        else { return false }

        let text = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }

        let submissionGeneration = selectionGeneration
        let overrides = pendingOverrides
        composerText = ""
        resetResponseText()
        clearFileChangeContexts()
        turnStatus = nil
        lastError = nil
        operationalError = nil
        retireCurrentTurnIdentity()
        startingTurnID = nil
        provisionalTurnEvents = []
        isSubmittingInput = true
        activeToolItemIDs.removeAll()
        publishPresentationState()
        defer {
            if isCurrentSubmission(generation: submissionGeneration, threadID: threadID) {
                isSubmittingInput = false
                publishPresentationState()
            }
        }

        do {
            let turn = try await service.startTurn(
                threadId: threadID,
                text: text,
                overrides: overrides
            )
            guard isCurrentSubmission(
                generation: submissionGeneration,
                threadID: threadID
            ) else { return true }
            if let model = overrides.model { effectiveModel = model }
            if let reviewer = overrides.approvalsReviewer { effectiveReviewer = reviewer }
            pendingOverrides = .inherited
            let provisionalTurnID = startingTurnID
            let matchingEvents = provisionalTurnEvents
            activeTurnID = turn.id
            petOwnedTurnID = turn.id
            isTurnActive = true
            startingTurnID = nil
            provisionalTurnEvents = []
            if provisionalTurnID == turn.id {
                for event in matchingEvents {
                    receive(event)
                }
            }
            return true
        } catch {
            guard isCurrentSubmission(
                generation: submissionGeneration,
                threadID: threadID
            ) else { return false }
            let observedProvisionalTurn = startingTurnID != nil
            let externalTurnID = provisionalActiveTurnID()
            petOwnedTurnID = nil
            startingTurnID = nil
            provisionalTurnEvents = []
            activeTurnID = externalTurnID
            isTurnActive = externalTurnID != nil
                || (!observedProvisionalTurn && threadInfo?.runtimeStatus == .active)
            if let threadInfo, observedProvisionalTurn {
                self.threadInfo = threadInfo.updating(
                    runtimeStatus: externalTurnID == nil ? .idle : .active
                )
            }
            restoreCapturedText(text)
            lastError = error.localizedDescription
            return false
        }
    }

    func steer() async {
        guard
            connectionState == .connected,
            canSteer,
            !isSubmittingInput,
            !liveVoice.presentation.blocksTyping,
            let service,
            let threadID = threadInfo?.id,
            let turnID = petOwnedTurnID
        else { return }

        let text = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let submissionGeneration = selectionGeneration
        composerText = ""
        isSubmittingInput = true
        lastError = nil
        operationalError = nil
        defer {
            if isCurrentSubmission(generation: submissionGeneration, threadID: threadID) {
                isSubmittingInput = false
            }
        }

        do {
            try await service.steerTurn(
                threadId: threadID,
                expectedTurnId: turnID,
                text: text
            )
            guard isCurrentSubmission(
                generation: submissionGeneration,
                threadID: threadID
            ) else { return }
        } catch {
            guard isCurrentSubmission(
                generation: submissionGeneration,
                threadID: threadID
            ) else { return }
            restoreCapturedText(text)
            lastError = error.localizedDescription
        }
    }

    @discardableResult
    func stop() async -> Bool {
        guard
            canSteer,
            let service,
            let threadID = threadInfo?.id,
            let turnID = petOwnedTurnID
        else { return false }

        do {
            try await service.interrupt(threadId: threadID, turnId: turnID)
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    func selectModel(_ model: String?) {
        let selection = model?.isEmpty == true ? nil : model
        pendingOverrides.model = selection == effectiveModel ? nil : selection
    }

    func selectReviewer(_ reviewer: ApprovalsReviewer?) {
        guard canOverrideReviewer else {
            pendingOverrides.approvalsReviewer = nil
            return
        }
        pendingOverrides.approvalsReviewer = reviewer == effectiveReviewer ? nil : reviewer
    }

    var canOverrideReviewer: Bool {
        threadInfo != nil && threadInfo?.approvalPolicy != "never"
    }

    var isExternallyActive: Bool {
        isTurnActive && !canSteer
    }

    var canSteer: Bool {
        isTurnActive
            && activeTurnID != nil
            && activeTurnID == petOwnedTurnID
    }

    var canChangeSelection: Bool {
        connectionState == .connected
            && !isTurnActive
            && !isSwitchingThread
            && !isSubmittingInput
    }

    var healthState: PetHealthState {
        let actionableRequests = pendingRequests.filter {
            !respondingRequestIDs.contains($0.id)
        }
        return Self.deriveHealthState(
            connectionState: connectionState,
            isSwitchingThread: isSwitchingThread,
            isStartingTurn: isSubmittingInput && petOwnedTurnID == nil,
            hasFolder: selectedFolderPath != nil,
            threadStatus: isTurnActive ? .active : threadInfo?.runtimeStatus,
            hasActionableApproval: actionableRequests.contains(where: \.isApproval),
            hasActionableInput: actionableRequests.contains(where: \.isInput),
            operationalError: operationalError
        )
    }

    static func deriveHealthState(
        connectionState: PetConnectionState,
        isSwitchingThread: Bool,
        isStartingTurn: Bool,
        hasFolder: Bool,
        threadStatus: ThreadRuntimeStatus?,
        hasActionableApproval: Bool,
        hasActionableInput: Bool,
        operationalError: String?
    ) -> PetHealthState {
        if let operationalError { return .error(operationalError) }
        if case let .failed(message) = connectionState { return .error(message) }
        if threadStatus == .systemError {
            return .error("Codex reported a system error.")
        }
        if connectionState == .disconnected { return .offline }
        if
            connectionState == .connecting
                || isSwitchingThread
                || isStartingTurn
        {
            return .connecting
        }
        guard connectionState == .connected else { return .unknown }
        guard hasFolder, let threadStatus else { return .needsFolder }
        if hasActionableApproval && hasActionableInput { return .needsAttention }
        if hasActionableApproval { return .needsApproval }
        if hasActionableInput { return .needsInput }
        switch threadStatus {
        case .active: return .working
        case .idle: return .ready
        case .notLoaded, .unknown: return .unknown
        case .systemError: return .error("Codex reported a system error.")
        }
    }

    func newTask() async {
        guard
            canChangeSelection,
            let service,
            let folder = selectedFolderPath
        else { return }
        await replaceSelection(folder: folder) {
            try await service.startThread(cwd: folder)
        }
    }

    func selectFolder(_ url: URL) async {
        guard
            canChangeSelection,
            let service
        else { return }
        guard let folder = Self.normalizedDirectory(url.path) else {
            lastError = "The selected folder is unavailable."
            return
        }
        await replaceSelection(folder: folder) {
            try await service.startThread(cwd: folder)
        }
    }

    func resumeRecentThread(_ summary: ThreadSummary) async {
        guard
            canChangeSelection,
            let service,
            let folder = selectedFolderPath,
            summary.cwd == folder
        else { return }
        await replaceSelection(folder: folder) {
            try await service.resumeThread(threadId: summary.id, cwd: folder)
        }
    }

    func answer(_ request: PendingServerRequest, with answer: ServerRequestAnswer) async {
        guard
            connectionState == .connected,
            let service,
            !respondingRequestIDs.contains(request.id),
            pendingRequests.contains(request)
        else { return }

        respondingRequestIDs.insert(request.id)
        autoResolutionTasks.removeValue(forKey: request.id)?.cancel()
        publishPresentationState()

        do {
            try await service.respond(requestId: request.id, result: answer.result)
        } catch {
            guard respondingRequestIDs.remove(request.id) != nil else { return }
            guard connectionState == .connected, self.service != nil else { return }
            lastError = error.localizedDescription
            publishPresentationState()
        }
    }

    private func replaceSelection(
        folder: String,
        operation: () async throws -> ThreadInfo
    ) async {
        guard let service else { return }
        bufferedSelectionEvents = []
        isSwitchingThread = true
        liveVoice.end(reason: .selectionChange)
        lastError = nil
        publishPresentationState()
        defer {
            isSwitchingThread = false
            publishPresentationState()
        }

        do {
            await liveVoice.waitForLocalMediaStop()
            let candidate = try await operation()
            let previous = threadInfo
            operationalError = nil
            let generation = commitSelection(folder: folder, thread: candidate)
            if
                let previous,
                previous.id != candidate.id,
                previous.runtimeStatus == .idle
            {
                try? await service.unsubscribeThread(threadId: previous.id)
            }
            await refreshDiscovery(using: service, cwd: folder, generation: generation)
        } catch {
            bufferedSelectionEvents = []
            lastError = error.localizedDescription
        }
    }

    @discardableResult
    private func commitSelection(folder: String, thread: ThreadInfo) -> Int {
        selectionGeneration &+= 1
        let generation = selectionGeneration
        let bufferedEvents = bufferedSelectionEvents.filter {
            Self.bufferableThreadID(for: $0) == thread.id
        }
        bufferedSelectionEvents = []
        clearPendingRequests()
        clearFileChangeContexts()
        resetResponseText()
        activeToolItemIDs.removeAll()
        turnStatus = nil
        activeTurnID = thread.activeTurnID
        petOwnedTurnID = nil
        startingTurnID = nil
        retiredTurnID = nil
        provisionalTurnEvents = []
        isSubmittingInput = false
        isTurnActive = thread.runtimeStatus == .active
        effectiveModel = thread.effectiveModel
        effectiveReviewer = thread.effectiveReviewer
        pendingOverrides = .inherited
        selectedFolderPath = folder
        threadInfo = thread
        preferences.selectedFolderPath = folder
        preferences.threadID = thread.id
        preferencesStore.save(preferences)
        publishPresentationState()
        for event in bufferedEvents {
            receive(event)
        }
        return generation
    }

    private func refreshDiscovery(
        using service: any CodexServing,
        cwd: String,
        generation: Int
    ) async {
        guard isCurrentSelection(generation: generation, cwd: cwd) else { return }
        discoveryWarning = nil
        do {
            let threads = try await service.listRecentThreads(cwd: cwd, limit: 10)
                .filter { $0.cwd == cwd }
                .sorted { $0.recencyDate > $1.recencyDate }
                .prefix(10)
                .map { $0 }
            guard isCurrentSelection(generation: generation, cwd: cwd) else { return }
            recentThreads = threads
        } catch {
            guard isCurrentSelection(generation: generation, cwd: cwd) else { return }
            recentThreads = []
            appendDiscoveryWarning("Recent tasks unavailable: \(error.localizedDescription)")
        }
        await refreshModels(using: service, generation: generation)
    }

    private func refreshModels(using service: any CodexServing, generation: Int) async {
        do {
            let models = try await service.listModels()
            guard generation == selectionGeneration else { return }
            modelOptions = models
        } catch {
            guard generation == selectionGeneration else { return }
            modelOptions = []
            appendDiscoveryWarning("Models unavailable: \(error.localizedDescription)")
        }
    }

    private func isCurrentSelection(generation: Int, cwd: String) -> Bool {
        generation == selectionGeneration && selectedFolderPath == cwd
    }

    private func isCurrentSubmission(generation: Int, threadID: String) -> Bool {
        connectionState == .connected
            && isSubmittingInput
            && generation == selectionGeneration
            && threadInfo?.id == threadID
    }

    private func appendDiscoveryWarning(_ warning: String) {
        if let discoveryWarning {
            self.discoveryWarning = discoveryWarning + "\n" + warning
        } else {
            discoveryWarning = warning
        }
    }

    private static func normalizedDirectory(_ path: String?) -> String? {
        guard let path, !path.isEmpty else { return nil }
        let url = URL(fileURLWithPath: path, isDirectory: true)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        var isDirectory = ObjCBool(false)
        guard
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
            isDirectory.boolValue
        else { return nil }
        return url.path
    }

    private static func isUnavailableResume(_ error: any Error) -> Bool {
        guard let rpcError = error as? RPCError else { return false }
        return rpcError.code == -32600
    }

    @discardableResult
    private func advanceServiceCallbackGeneration() -> UInt64 {
        serviceCallbackGeneration &+= 1
        return serviceCallbackGeneration
    }

    private func isCurrentConnectionTransition(_ generation: UInt64) -> Bool {
        serviceCallbackGeneration == generation
            && connectionTransitionGeneration == generation
    }

    private func receive(
        _ event: CodexEvent,
        serviceCallbackGeneration: UInt64
    ) {
        guard serviceCallbackGeneration == self.serviceCallbackGeneration else {
            return
        }
        receive(event)
    }

    func receive(_ event: CodexEvent) {
        switch event {
        case let .realtime(realtime):
            liveVoice.consume(
                realtime,
                selectedThreadID: threadInfo?.id
            )
            return
        case let .realtimeProtocolError(threadID, message):
            liveVoice.consumeProtocolError(
                threadID: threadID,
                message: message
            )
            return
        default:
            break
        }
        if bufferSelectionEventIfNeeded(event) { return }
        if bufferProvisionalTurnEventIfNeeded(event) { return }
        defer { publishPresentationState() }
        switch event {
        case let .connected(info):
            connectionInfo = info

        case .threadReady:
            break

        case let .turnStarted(threadID, id):
            guard threadID == threadInfo?.id else { return }
            guard id != retiredTurnID else { return }
            if let activeTurnID {
                if activeTurnID == id {
                    guard isTurnActive else { return }
                } else {
                    retireCurrentTurnIdentity()
                }
            }
            if let petOwnedTurnID {
                if petOwnedTurnID == id {
                    guard isTurnActive, activeTurnID == id else { return }
                } else {
                    retireTurnIdentity(petOwnedTurnID)
                    self.petOwnedTurnID = nil
                }
            }
            clearFileChangeContexts()
            activeToolItemIDs.removeAll()
            turnStatus = nil
            activeTurnID = id
            isTurnActive = true

        case let .agentDelta(threadID, turnID, _, delta):
            guard
                threadID == threadInfo?.id,
                turnID == activeTurnID,
                turnID == petOwnedTurnID
            else { return }
            appendResponse(delta)

        case let .itemStarted(threadID, turnID, item):
            guard
                threadID == threadInfo?.id,
                turnID == activeTurnID
            else { return }
            if let itemID = Self.activeToolItemID(from: item) {
                activeToolItemIDs.insert(itemID)
            }
            guard turnID == petOwnedTurnID else { return }
            cacheFileChange(item)

        case let .itemCompleted(threadID, turnID, item):
            guard
                threadID == threadInfo?.id,
                turnID == activeTurnID
            else { return }
            if let itemID = Self.activeToolItemID(from: item) {
                activeToolItemIDs.remove(itemID)
            }
            guard turnID == petOwnedTurnID else { return }
            cacheFileChange(item)

        case let .turnCompleted(threadID, turnID, status, message):
            guard threadID == threadInfo?.id else { return }
            guard turnID != retiredTurnID else { return }
            if let activeTurnID {
                guard turnID == activeTurnID else { return }
            } else {
                guard
                    petOwnedTurnID == nil,
                    threadInfo?.runtimeStatus == .active
                else { return }
            }
            finishTurn(turnID: turnID, status: status, message: message)

        case let .retryingError(threadID, turnID, message, willRetry):
            guard
                threadID == threadInfo?.id,
                turnID == activeTurnID,
                turnID == petOwnedTurnID
            else { return }
            lastError = willRetry ? "Retrying: \(message)" : message
            if !willRetry { operationalError = message }

        case let .threadStatusChanged(threadID, status):
            guard threadID == threadInfo?.id, let threadInfo else { return }
            let wasTurnActive = isTurnActive
            self.threadInfo = threadInfo.updating(runtimeStatus: status)
            if status == .active, !wasTurnActive {
                retireCurrentTurnIdentity()
            }
            isTurnActive = status == .active
            if status != .active { activeToolItemIDs.removeAll() }

        case let .pendingRequest(request):
            if let turnID = request.turnID, turnID == retiredTurnID { return }
            guard
                request.threadID == threadInfo?.id,
                !respondingRequestIDs.contains(request.id)
            else { return }
            upsertPendingRequest(request)
            scheduleAutoResolutionIfNeeded(for: request)

        case let .requestResolved(threadID, id):
            guard threadID == threadInfo?.id else { return }
            respondingRequestIDs.remove(id)
            autoResolutionTasks.removeValue(forKey: id)?.cancel()
            pendingRequests.removeAll { $0.id == id }

        case let .compatibilityError(threadID, turnID, message):
            guard threadID == nil || threadID == threadInfo?.id else { return }
            if let turnID, turnID == retiredTurnID { return }
            lastError = message
            operationalError = message

        case .realtime, .realtimeProtocolError:
            break

        case let .disconnected(message):
            advanceServiceCallbackGeneration()
            connectionTransitionGeneration = nil
            liveVoice.end(reason: .disconnect)
            liveVoice.connectionDidReset(
                availability: .unavailable(.notConnected)
            )
            selectionGeneration &+= 1
            connectionState = .disconnected
            connectionInfo = nil
            threadInfo = nil
            effectiveModel = nil
            effectiveReviewer = nil
            pendingOverrides = .inherited
            isTurnActive = false
            activeTurnID = nil
            petOwnedTurnID = nil
            startingTurnID = nil
            retiredTurnID = nil
            provisionalTurnEvents = []
            bufferedSelectionEvents = []
            isSubmittingInput = false
            turnStatus = nil
            activeToolItemIDs.removeAll()
            lastError = message
            clearPendingRequests()
            clearFileChangeContexts()
        }
    }

    private func bufferProvisionalTurnEventIfNeeded(_ event: CodexEvent) -> Bool {
        guard
            isSubmittingInput,
            petOwnedTurnID == nil,
            let identity = Self.turnIdentity(for: event),
            identity.threadID == threadInfo?.id
        else { return false }
        guard identity.turnID != retiredTurnID else { return true }

        if case .turnStarted = event, startingTurnID != identity.turnID {
            startingTurnID = identity.turnID
            provisionalTurnEvents = []
        } else if startingTurnID == nil {
            startingTurnID = identity.turnID
        }
        guard startingTurnID == identity.turnID else { return true }

        if provisionalTurnEvents.count == Self.selectionEventBufferLimit {
            provisionalTurnEvents.removeFirst()
        }
        provisionalTurnEvents.append(event)
        return true
    }

    private static func turnIdentity(
        for event: CodexEvent
    ) -> (threadID: String, turnID: String)? {
        switch event {
        case let .turnStarted(threadID, turnID),
            let .agentDelta(threadID, turnID, _, _),
            let .itemStarted(threadID, turnID, _),
            let .itemCompleted(threadID, turnID, _),
            let .turnCompleted(threadID, turnID, _, _),
            let .retryingError(threadID, turnID, _, _):
            (threadID, turnID)
        case .connected, .threadReady, .threadStatusChanged, .pendingRequest,
            .requestResolved, .compatibilityError, .realtime, .realtimeProtocolError,
            .disconnected:
            nil
        }
    }

    private func provisionalActiveTurnID() -> String? {
        guard let startingTurnID else { return nil }
        var isActive = false
        for event in provisionalTurnEvents {
            switch event {
            case .turnStarted, .agentDelta, .itemStarted, .itemCompleted, .retryingError:
                isActive = true
            case .turnCompleted:
                isActive = false
            case .connected, .threadReady, .threadStatusChanged, .pendingRequest,
                .requestResolved, .compatibilityError, .realtime, .realtimeProtocolError,
                .disconnected:
                break
            }
        }
        return isActive ? startingTurnID : nil
    }

    private func bufferSelectionEventIfNeeded(_ event: CodexEvent) -> Bool {
        guard
            connectionState == .connecting || isSwitchingThread,
            let threadID = Self.bufferableThreadID(for: event),
            threadID != threadInfo?.id
        else { return false }

        if bufferedSelectionEvents.count == Self.selectionEventBufferLimit {
            bufferedSelectionEvents.removeFirst()
        }
        bufferedSelectionEvents.append(event)
        return true
    }

    private static func bufferableThreadID(for event: CodexEvent) -> String? {
        switch event {
        case let .turnStarted(threadID, _),
            let .turnCompleted(threadID, _, _, _),
            let .threadStatusChanged(threadID, _),
            let .requestResolved(threadID, _):
            threadID
        case let .pendingRequest(request):
            request.threadID
        case let .compatibilityError(threadID, _, _):
            threadID
        case .connected, .threadReady, .agentDelta, .itemStarted, .itemCompleted,
            .retryingError, .realtime, .realtimeProtocolError, .disconnected:
            nil
        }
    }

    private func retireCurrentTurnIdentity() {
        if let turnID = activeTurnID ?? petOwnedTurnID {
            retireTurnIdentity(turnID)
        }
        activeTurnID = nil
        petOwnedTurnID = nil
    }

    private func retireTurnIdentity(_ turnID: String) {
        retiredTurnID = turnID
        clearPendingRequests(forTurnID: turnID)
    }

    private func finishTurn(
        turnID: String,
        status: TurnStatus,
        message: String?
    ) {
        retiredTurnID = turnID
        isTurnActive = false
        activeTurnID = nil
        petOwnedTurnID = nil
        startingTurnID = nil
        provisionalTurnEvents = []
        activeToolItemIDs.removeAll()
        turnStatus = status
        if let message { lastError = message }
        if status == .failed {
            operationalError = message ?? "Codex turn failed."
        } else {
            operationalError = nil
        }
        if let threadInfo, threadInfo.runtimeStatus == .active {
            self.threadInfo = threadInfo.updating(runtimeStatus: .idle)
        }
        clearPendingRequests()
        clearFileChangeContexts()
    }

    func setKeepsLatestReplyVisible(_ enabled: Bool) {
        guard keepsLatestReplyVisible != enabled else { return }
        keepsLatestReplyVisible = enabled
        preferences.keepsLatestReplyVisible = enabled
        preferencesStore.save(preferences)
    }

    func approvalDetails(for request: PendingServerRequest) -> [ApprovalDetail] {
        var details: [ApprovalDetail] = []

        func append(_ label: String, _ value: JSONValue?) {
            guard let value, value != .null else { return }
            details.append(
                ApprovalDetail(
                    label: label,
                    value: value.stringValue ?? value.prettyPrinted
                )
            )
        }

        append("Command", request.params["command"])
        append("Command actions", request.params["commandActions"])
        append("Working directory", request.params["cwd"])
        append("Reason", request.params["reason"])
        append("Diff", request.params["diff"])
        if request.kind == .fileApproval {
            if let context = fileChangeContext(for: request) {
                details.append(ApprovalDetail(label: "Requested changes", value: context.text))
            } else {
                details.append(
                    ApprovalDetail(
                        label: "Requested changes unavailable",
                        value: "The file-change details were unavailable or exceeded the display budget. Allowing this request is disabled."
                    )
                )
            }
        }
        append("Granted write root", request.params["grantRoot"])
        append("Network access", request.params["networkApprovalContext"])
        append("Additional permissions", request.params["additionalPermissions"])
        append("Execution policy amendment", request.params["proposedExecpolicyAmendment"])
        append("Network policy amendments", request.params["proposedNetworkPolicyAmendments"])
        return details
    }

    func approvalDecisions(for request: PendingServerRequest) -> [ApprovalDecision] {
        let decisions = request.availableApprovalDecisions
        guard request.kind == .fileApproval, fileChangeContext(for: request) == nil else {
            return decisions
        }
        return decisions.filter { $0 == .decline || $0 == .cancel }
    }

    private func upsertPendingRequest(_ request: PendingServerRequest) {
        var updated = pendingRequests
        if let index = updated.firstIndex(where: { $0.id == request.id }) {
            updated[index] = request
        } else {
            updated.append(request)
        }
        pendingRequests = updated
    }

    private func scheduleAutoResolutionIfNeeded(for request: PendingServerRequest) {
        autoResolutionTasks.removeValue(forKey: request.id)?.cancel()
        guard
            request.kind == .userInput,
            let milliseconds = request.autoResolutionMilliseconds,
            milliseconds > 0
        else { return }

        autoResolutionTasks[request.id] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(milliseconds))
            guard
                !Task.isCancelled,
                let self,
                self.pendingRequests.contains(where: { $0.id == request.id })
            else { return }
            self.autoResolutionTasks.removeValue(forKey: request.id)
            await self.answer(request, with: request.autoResolvedUserInput)
        }
    }

    private func clearPendingRequests() {
        for task in autoResolutionTasks.values { task.cancel() }
        autoResolutionTasks.removeAll()
        respondingRequestIDs.removeAll()
        pendingRequests.removeAll()
    }

    private func clearPendingRequests(forTurnID turnID: String) {
        let requestIDs = Set(
            pendingRequests.lazy
                .filter { $0.turnID == turnID }
                .map(\.id)
        )
        for requestID in requestIDs {
            autoResolutionTasks.removeValue(forKey: requestID)?.cancel()
        }
        respondingRequestIDs.subtract(requestIDs)
        pendingRequests.removeAll { $0.turnID == turnID }
    }

    private func cacheFileChange(_ item: JSONValue) {
        guard
            item["type"]?.stringValue == "fileChange",
            let id = item["id"]?.stringValue
        else { return }

        if let previous = fileChangeContexts.removeValue(forKey: id) {
            fileChangeContextByteCount -= previous.byteCount
        }

        let text = item.prettyPrinted
        let byteCount = text.utf8.count
        guard
            fileChangeContexts.count < Self.fileChangeContextCountLimit,
            byteCount <= Self.fileChangeContextByteLimit - fileChangeContextByteCount
        else { return }

        fileChangeContexts[id] = FileChangeDisplayContext(text: text, byteCount: byteCount)
        fileChangeContextByteCount += byteCount
    }

    private func fileChangeContext(
        for request: PendingServerRequest
    ) -> FileChangeDisplayContext? {
        guard let itemID = request.params["itemId"]?.stringValue else { return nil }
        return fileChangeContexts[itemID]
    }

    private func clearFileChangeContexts() {
        fileChangeContexts.removeAll()
        fileChangeContextByteCount = 0
    }

    private func resetResponseText() {
        let changed = !responseText.isEmpty
        responseText = ""
        responseTextByteCount = 0
        responseWasTruncated = false
        if changed { responseRevision &+= 1 }
    }

    private func restoreCapturedText(_ text: String) {
        guard composerText != text else { return }
        if composerText.isEmpty {
            composerText = text
        } else {
            composerText = text + "\n" + composerText
        }
    }

    private func appendResponse(_ delta: String) {
        guard !responseWasTruncated else { return }
        let previous = responseText
        let deltaByteCount = delta.utf8.count
        if responseTextByteCount + deltaByteCount <= Self.responseTextByteLimit {
            responseText.append(delta)
            responseTextByteCount += deltaByteCount
        } else {
            let contentLimit = Self.responseTextByteLimit - Self.responseTruncationMarker.utf8.count
            let retained = Self.utf8Prefix(responseText, byteLimit: contentLimit)
            let remaining = contentLimit - retained.utf8.count
            let appended = Self.utf8Prefix(delta, byteLimit: remaining)
            responseText = retained + appended + Self.responseTruncationMarker
            responseTextByteCount = responseText.utf8.count
            responseWasTruncated = true
        }
        if responseText != previous { responseRevision &+= 1 }
    }

    private static func utf8Prefix(_ value: String, byteLimit: Int) -> String {
        guard byteLimit > 0 else { return "" }
        let data = Data(value.utf8)
        guard data.count > byteLimit else { return value }

        var length = byteLimit
        while length > 0 {
            if let prefix = String(data: Data(data.prefix(length)), encoding: .utf8) {
                return prefix
            }
            length -= 1
        }
        return ""
    }

    private static func activeToolItemID(from item: JSONValue) -> String? {
        guard
            let id = item["id"]?.stringValue,
            let type = item["type"]?.stringValue,
            type != "agentMessage",
            type != "userMessage"
        else { return nil }
        return id
    }

    private func publishPresentationState() {
        let requests = pendingRequests.compactMap { request -> PetPresentationRequest? in
            guard !respondingRequestIDs.contains(request.id) else { return nil }
            return PetPresentationRequest(
                id: request.id,
                kind: PetPresentationRequestKind(request.kind)
            )
        }
        presentationState = PetPresentationState(
            health: PetPresentationHealth(healthState),
            taskID: threadInfo?.id,
            turnID: activeTurnID,
            petOwnsTurn: canSteer,
            turnStatus: turnStatus.map(PetPresentationTurnStatus.init),
            responseRevision: responseRevision,
            activeToolCount: activeToolItemIDs.count,
            pendingAttentionRequests: requests
        )
    }
}
