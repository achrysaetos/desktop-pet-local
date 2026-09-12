import Foundation

struct LocalCharacterConfiguration: Equatable, Sendable {
    var reducedMotion: Bool
    var renderPolicy: CharacterRenderPolicy
    var avatar: CharacterAvatar
    var scale: CharacterScale
    var dancing: Bool

    static let `default` = LocalCharacterConfiguration(
        reducedMotion: false,
        renderPolicy: .active,
        avatar: .female,
        scale: .medium,
        dancing: false
    )
}

@MainActor
final class LocalCharacterAdapter {
    private struct SnapshotContent: Equatable {
        let contextEpoch: UInt64
        let mode: CharacterMode
        let isStreaming: Bool
        let reducedMotion: Bool
        let renderPolicy: CharacterRenderPolicy
        let avatar: CharacterAvatar
        let scale: CharacterScale
        let dancing: Bool
    }

    private let onSnapshot: @MainActor (CharacterSnapshot) -> Void
    private let onEvent: @MainActor (CharacterEvent) -> Void

    private(set) var snapshot: CharacterSnapshot?
    private var content: SnapshotContent?
    private var revision: UInt64 = 0
    private var contextEpoch: UInt64 = 0
    private var nextEventSequence: UInt64 = 0
    private var previousConversationID: String?
    private var previousPhase: LocalChatPresentation.Phase?
    private var hydrated = false

    init(
        onSnapshot: @escaping @MainActor (CharacterSnapshot) -> Void,
        onEvent: @escaping @MainActor (CharacterEvent) -> Void
    ) {
        self.onSnapshot = onSnapshot
        self.onEvent = onEvent
    }

    func hydrate(
        presentation: LocalChatPresentation,
        configuration: LocalCharacterConfiguration
    ) {
        apply(
            presentation: presentation,
            configuration: configuration,
            suppressEvents: true,
            forceSnapshot: true
        )
        hydrated = true
    }

    func runtimeBecameReady(
        presentation: LocalChatPresentation,
        configuration: LocalCharacterConfiguration
    ) {
        guard hydrated else {
            hydrate(presentation: presentation, configuration: configuration)
            return
        }
        apply(
            presentation: presentation,
            configuration: configuration,
            suppressEvents: true,
            forceSnapshot: true
        )
    }

    func update(
        presentation: LocalChatPresentation,
        configuration: LocalCharacterConfiguration
    ) {
        guard hydrated else {
            hydrate(presentation: presentation, configuration: configuration)
            return
        }
        apply(
            presentation: presentation,
            configuration: configuration,
            suppressEvents: false,
            forceSnapshot: false
        )
    }

    private func apply(
        presentation: LocalChatPresentation,
        configuration: LocalCharacterConfiguration,
        suppressEvents: Bool,
        forceSnapshot: Bool
    ) {
        if hydrated, previousConversationID != presentation.conversationID {
            contextEpoch &+= 1
            previousPhase = nil
        }

        if !suppressEvents, let previousPhase, previousPhase != presentation.phase {
            if presentation.phase == .ready,
               previousPhase == .working || previousPhase == .streaming {
                emit(.turnCompleted)
            } else if presentation.phase == .failed, previousPhase != .failed {
                emit(.turnFailed)
            }
        }

        previousConversationID = presentation.conversationID
        previousPhase = presentation.phase

        let newContent = SnapshotContent(
            contextEpoch: contextEpoch,
            mode: CharacterMode(presentation.phase),
            isStreaming: presentation.phase == .streaming,
            reducedMotion: configuration.reducedMotion,
            renderPolicy: configuration.renderPolicy,
            avatar: configuration.avatar,
            scale: configuration.scale,
            dancing: configuration.dancing
        )
        if content != nil, content != newContent {
            revision &+= 1
        }
        guard forceSnapshot || content != newContent || snapshot == nil else { return }
        content = newContent
        let newSnapshot = CharacterSnapshot(
            revision: revision,
            contextEpoch: contextEpoch,
            mode: newContent.mode,
            isStreaming: newContent.isStreaming,
            hasActiveTool: false,
            reducedMotion: newContent.reducedMotion,
            renderPolicy: newContent.renderPolicy,
            avatar: newContent.avatar,
            scale: newContent.scale,
            dancing: newContent.dancing
        )
        snapshot = newSnapshot
        onSnapshot(newSnapshot)
    }

    private func emit(_ kind: CharacterEventKind) {
        onEvent(CharacterEvent(
            sequence: nextEventSequence,
            contextEpoch: contextEpoch,
            kind: kind
        ))
        nextEventSequence &+= 1
    }
}

private extension CharacterMode {
    init(_ phase: LocalChatPresentation.Phase) {
        switch phase {
        case .needsModel: self = .needsFolder
        case .connecting: self = .connecting
        case .ready: self = .ready
        case .working, .streaming: self = .working
        case .failed: self = .error
        }
    }
}
