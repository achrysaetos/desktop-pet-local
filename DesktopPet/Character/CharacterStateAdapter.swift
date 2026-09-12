import Foundation

struct CharacterSnapshotConfiguration: Equatable, Sendable {
    var reducedMotion: Bool
    var renderPolicy: CharacterRenderPolicy
    var avatar: CharacterAvatar
    var scale: CharacterScale
    var dancing: Bool

    init(
        reducedMotion: Bool,
        renderPolicy: CharacterRenderPolicy,
        avatar: CharacterAvatar,
        scale: CharacterScale,
        dancing: Bool = false
    ) {
        self.reducedMotion = reducedMotion
        self.renderPolicy = renderPolicy
        self.avatar = avatar
        self.scale = scale
        self.dancing = dancing
    }

    static let `default` = CharacterSnapshotConfiguration(
        reducedMotion: false,
        renderPolicy: .active,
        avatar: .female,
        scale: .medium,
        dancing: false
    )
}

protocol CharacterDebounceCancellation: AnyObject {
    func cancel()
}

@MainActor
protocol CharacterDebounceScheduling: AnyObject {
    func schedule(
        after delay: TimeInterval,
        action: @escaping @MainActor () -> Void
    ) -> any CharacterDebounceCancellation
}

@MainActor
final class CharacterTaskDebounceScheduler: CharacterDebounceScheduling {
    func schedule(
        after delay: TimeInterval,
        action: @escaping @MainActor () -> Void
    ) -> any CharacterDebounceCancellation {
        let task = Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            action()
        }
        return CharacterTaskDebounceCancellation(task: task)
    }
}

private final class CharacterTaskDebounceCancellation: CharacterDebounceCancellation {
    private let task: Task<Void, Never>

    init(task: Task<Void, Never>) {
        self.task = task
    }

    func cancel() {
        task.cancel()
    }
}

@MainActor
final class CharacterStateAdapter {
    static let streamingDebounceSeconds: TimeInterval = 0.7

    private struct SnapshotContent: Equatable {
        let contextEpoch: UInt64
        let mode: CharacterMode
        let isStreaming: Bool
        let liveAssistantSpeaking: Bool
        let hasActiveTool: Bool
        let reducedMotion: Bool
        let renderPolicy: CharacterRenderPolicy
        let avatar: CharacterAvatar
        let scale: CharacterScale
        let dancing: Bool
    }

    private struct TrackedTurn {
        let taskID: String?
        let turnID: String
    }

    private struct TerminalIdentity: Hashable {
        let taskID: String?
        let turnID: String
        let status: Int
    }

    private let scheduler: any CharacterDebounceScheduling
    private let onSnapshot: @MainActor (CharacterSnapshot) -> Void
    private let onEvent: @MainActor (CharacterEvent) -> Void

    private(set) var snapshot: CharacterSnapshot?
    private var snapshotContent: SnapshotContent?
    private var snapshotRevision: UInt64 = 0
    private var contextEpoch: UInt64 = 0
    private var nextEventSequence: UInt64 = 0
    private var currentTaskID: String?
    private var contextTurnID: String?
    private var trackedTurn: TrackedTurn?
    private var seenTerminalEvents: Set<TerminalIdentity> = []
    private var seenRequestIDs: Set<RPCID> = []
    private var lastResponseRevision: UInt64?
    private var isStreaming = false
    private var streamingGeneration: UInt64 = 0
    private var streamingCancellation: (any CharacterDebounceCancellation)?
    private var latestPresentation = PetPresentationState.offline
    private var latestLiveAssistantSpeaking = false
    private var latestConfiguration = CharacterSnapshotConfiguration.default
    private var hydrated = false

    init(
        scheduler: any CharacterDebounceScheduling = CharacterTaskDebounceScheduler(),
        onSnapshot: @escaping @MainActor (CharacterSnapshot) -> Void,
        onEvent: @escaping @MainActor (CharacterEvent) -> Void
    ) {
        self.scheduler = scheduler
        self.onSnapshot = onSnapshot
        self.onEvent = onEvent
    }

    func hydrate(
        presentation: PetPresentationState,
        liveAssistantSpeaking: Bool = false,
        configuration: CharacterSnapshotConfiguration
    ) {
        apply(
            presentation: presentation,
            liveAssistantSpeaking: liveAssistantSpeaking,
            configuration: configuration,
            suppressEvents: true,
            forceSnapshot: true
        )
        hydrated = true
    }

    func runtimeBecameReady(
        presentation: PetPresentationState,
        liveAssistantSpeaking: Bool = false,
        configuration: CharacterSnapshotConfiguration
    ) {
        if !hydrated {
            hydrate(
                presentation: presentation,
                liveAssistantSpeaking: liveAssistantSpeaking,
                configuration: configuration
            )
            return
        }
        apply(
            presentation: presentation,
            liveAssistantSpeaking: liveAssistantSpeaking,
            configuration: configuration,
            suppressEvents: true,
            forceSnapshot: true
        )
    }

    func update(
        presentation: PetPresentationState,
        liveAssistantSpeaking: Bool = false,
        configuration: CharacterSnapshotConfiguration
    ) {
        guard hydrated else {
            hydrate(
                presentation: presentation,
                liveAssistantSpeaking: liveAssistantSpeaking,
                configuration: configuration
            )
            return
        }
        apply(
            presentation: presentation,
            liveAssistantSpeaking: liveAssistantSpeaking,
            configuration: configuration,
            suppressEvents: false,
            forceSnapshot: false
        )
    }

    func exceptionalSuccess() {
        emit(.exceptionalSuccess)
    }

    func dispose() {
        streamingCancellation?.cancel()
        streamingCancellation = nil
        streamingGeneration &+= 1
    }

    private func apply(
        presentation: PetPresentationState,
        liveAssistantSpeaking: Bool,
        configuration: CharacterSnapshotConfiguration,
        suppressEvents: Bool,
        forceSnapshot: Bool
    ) {
        let taskChanged = hydrated && presentation.taskID != currentTaskID
        let differentTurnBecameActive = hydrated
            && presentation.turnID != nil
            && (
                presentation.turnID != contextTurnID
                    || presentation.taskID != currentTaskID
            )
        if taskChanged || differentTurnBecameActive {
            advanceContext()
            trackedTurn = nil
        }
        if !hydrated || taskChanged || differentTurnBecameActive {
            currentTaskID = presentation.taskID
            contextTurnID = presentation.turnID
        }
        let suppressEvents = suppressEvents || taskChanged

        updateStreaming(
            presentation: presentation,
            suppressPulse: suppressEvents || !hydrated
        )
        let pendingKinds = updateTurn(presentation, suppressEvents: suppressEvents)
            + updateRequests(
                presentation.pendingAttentionRequests,
                suppressEvents: suppressEvents
            )
        latestPresentation = presentation
        latestLiveAssistantSpeaking = liveAssistantSpeaking
        latestConfiguration = configuration
        publishSnapshot(force: forceSnapshot)
        for kind in pendingKinds {
            emit(kind)
        }
        lastResponseRevision = presentation.responseRevision
        currentTaskID = presentation.taskID
    }

    private func advanceContext() {
        contextEpoch &+= 1
        seenTerminalEvents.removeAll(keepingCapacity: true)
        seenRequestIDs.removeAll(keepingCapacity: true)
    }

    private func updateStreaming(
        presentation: PetPresentationState,
        suppressPulse: Bool
    ) {
        let ownsActiveTurn = presentation.petOwnsTurn && presentation.turnID != nil
        guard ownsActiveTurn else {
            cancelStreaming(clear: true)
            return
        }
        guard let previousRevision = lastResponseRevision else {
            if suppressPulse { isStreaming = false }
            return
        }
        guard presentation.responseRevision != previousRevision else { return }
        guard !suppressPulse else { return }

        isStreaming = true
        streamingCancellation?.cancel()
        streamingGeneration &+= 1
        let generation = streamingGeneration
        streamingCancellation = scheduler.schedule(after: Self.streamingDebounceSeconds) {
            [weak self] in
            guard let self, self.streamingGeneration == generation else { return }
            self.streamingCancellation = nil
            self.isStreaming = false
            self.publishSnapshot(force: false)
        }
    }

    private func cancelStreaming(clear: Bool) {
        streamingCancellation?.cancel()
        streamingCancellation = nil
        streamingGeneration &+= 1
        if clear { isStreaming = false }
    }

    private func updateTurn(
        _ presentation: PetPresentationState,
        suppressEvents: Bool
    ) -> [CharacterEventKind] {
        if let turnID = presentation.turnID {
            if
                trackedTurn?.turnID != turnID
                    || trackedTurn?.taskID != presentation.taskID
            {
                trackedTurn = TrackedTurn(
                    taskID: presentation.taskID,
                    turnID: turnID
                )
            }
            return []
        }

        guard let trackedTurn, let status = presentation.turnStatus else { return [] }
        let identity = TerminalIdentity(
            taskID: trackedTurn.taskID,
            turnID: trackedTurn.turnID,
            status: terminalStatusCode(status)
        )
        self.trackedTurn = nil
        guard seenTerminalEvents.insert(identity).inserted, !suppressEvents else { return [] }

        switch status {
        case .completed:
            return [.turnCompleted]
        case .interrupted:
            return [.turnInterrupted]
        case .failed:
            return [.turnFailed]
        case .unknown:
            return []
        }
    }

    private func updateRequests(
        _ requests: [PetPresentationRequest],
        suppressEvents: Bool
    ) -> [CharacterEventKind] {
        var events: [CharacterEventKind] = []
        for request in requests where seenRequestIDs.insert(request.id).inserted {
            if !suppressEvents {
                events.append(.requestArrived)
            }
        }
        return events
    }

    private func emit(_ kind: CharacterEventKind) {
        onEvent(CharacterEvent(
            sequence: nextEventSequence,
            contextEpoch: contextEpoch,
            kind: kind
        ))
        nextEventSequence &+= 1
    }

    private func publishSnapshot(force: Bool) {
        let content = SnapshotContent(
            contextEpoch: contextEpoch,
            mode: CharacterMode(latestPresentation.health),
            isStreaming: isStreaming,
            liveAssistantSpeaking: latestLiveAssistantSpeaking,
            hasActiveTool: latestPresentation.activeToolCount > 0,
            reducedMotion: latestConfiguration.reducedMotion,
            renderPolicy: latestConfiguration.renderPolicy,
            avatar: latestConfiguration.avatar,
            scale: latestConfiguration.scale,
            dancing: latestConfiguration.dancing
        )
        if snapshotContent != nil, snapshotContent != content {
            snapshotRevision &+= 1
        }
        guard force || snapshotContent != content || snapshot == nil else { return }
        snapshotContent = content
        let snapshot = CharacterSnapshot(
            revision: snapshotRevision,
            contextEpoch: content.contextEpoch,
            mode: content.mode,
            isStreaming: content.isStreaming || content.liveAssistantSpeaking,
            hasActiveTool: content.hasActiveTool,
            reducedMotion: content.reducedMotion,
            renderPolicy: content.renderPolicy,
            avatar: content.avatar,
            scale: content.scale,
            dancing: content.dancing
        )
        self.snapshot = snapshot
        onSnapshot(snapshot)
    }

    private func terminalStatusCode(_ status: PetPresentationTurnStatus) -> Int {
        switch status {
        case .completed: 0
        case .interrupted: 1
        case .failed: 2
        case .unknown: 3
        }
    }
}

private extension CharacterMode {
    init(_ health: PetPresentationHealth) {
        switch health {
        case .offline: self = .offline
        case .connecting: self = .connecting
        case .needsFolder: self = .needsFolder
        case .ready: self = .ready
        case .working: self = .working
        case .needsApproval: self = .needsApproval
        case .needsInput: self = .needsInput
        case .needsAttention: self = .needsAttention
        case .unknown: self = .unknown
        case .error: self = .error
        }
    }
}
