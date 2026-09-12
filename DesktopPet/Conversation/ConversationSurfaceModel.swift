import Combine
import Foundation

enum ConversationSurfaceState: Equatable, Sendable {
    case hidden
    case passive
    case composing
    case waiting
}

enum ConversationSurfaceAction: Equatable, Sendable {
    case send
}

@MainActor
protocol ConversationScheduleCancellation: AnyObject {
    func cancel()
}

@MainActor
protocol ConversationScheduling: AnyObject {
    var now: Date { get }

    func schedule(
        at date: Date,
        action: @escaping @MainActor () -> Void
    ) -> any ConversationScheduleCancellation
}

@MainActor
final class ConversationSurfaceModel: ObservableObject {
    @Published private(set) var state: ConversationSurfaceState = .hidden
    @Published private(set) var messages: [ConversationDisplayMessage] = []
    @Published private(set) var liveStatus: ConversationDisplayMessage?
    @Published private(set) var isStopEnabled = false
    @Published private(set) var voiceComposer:
        ConversationVoiceComposerPresentation = .text(failureHint: nil)

    var voiceComposerDisplayText: String {
        let transcript = voiceComposer.displayText
        guard voiceComposer.isVoiceActive, transcript.isEmpty else {
            return transcript
        }
        return liveStatus?.text ?? ""
    }

    var displayedLiveStatus: ConversationDisplayMessage? {
        voiceComposer.isVoiceActive ? nil : liveStatus
    }

    var waitingStatusText: String {
        liveStatus?.text ?? "Thinking…"
    }

    var showsComposerInteraction: Bool {
        showsComposerInteraction(in: state)
    }

    func showsComposerInteraction(
        in surfaceState: ConversationSurfaceState
    ) -> Bool {
        surfaceState == .composing
            || (voiceComposer.isVoiceActive && surfaceState != .hidden)
    }

    var hasBubbleContent: Bool {
        !messages.isEmpty
            || (displayedLiveStatus != nil && state != .waiting)
            || showsComposerInteraction
            || state == .waiting
    }

    var voiceComposerAccessibilityLabel: String {
        guard voiceComposer.isVoiceActive else {
            return "Message Desktop Pet"
        }
        return voiceComposer.displayText.isEmpty && liveStatus != nil
            ? "Desktop Pet task status"
            : "Live Voice transcript"
    }

    private let scheduler: any ConversationScheduling
    private var projection = ConversationHistoryProjection()
    private var voiceProjection = ConversationVoiceProjection()
    private var taskID: String?
    private var scheduledTransition: (any ConversationScheduleCancellation)?
    private var hasStopOwnership = false
    private var interruptSubmitted = false
    private var isDisposed = false

    init(scheduler: any ConversationScheduling = MainConversationScheduler()) {
        self.scheduler = scheduler
    }

    func consume(
        _ presentation: PetPresentationState,
        responseText: () -> String
    ) {
        guard !isDisposed else { return }
        if taskID != presentation.taskID {
            taskID = presentation.taskID
            voiceProjection.discardTaskScopedAssistantReply()
            if !voiceProjection.composer.isVoiceActive {
                voiceProjection = ConversationVoiceProjection()
                voiceComposer = voiceProjection.composer
            }
        }
        projection.consume(
            presentation,
            responseText: responseText,
            now: scheduler.now
        )
        refresh()
    }

    func consumeVoice(_ presentation: LiveVoicePresentation) {
        guard !isDisposed else { return }
        if let reply = voiceProjection.consume(
            presentation,
            now: scheduler.now
        ) {
            projection.presentLatest(reply)
        }
        voiceComposer = voiceProjection.composer
        refresh()
    }

    func activate() {
        guard state != .waiting else { return }
        restoreLatestReply()
        state = .composing
    }

    func dismissLatestReply() {
        guard projection.requestLatestDismissal(at: scheduler.now) else { return }
        refresh()
    }

    func restoreLatestReply() {
        _ = projection.visibleMessages(at: scheduler.now)
        _ = projection.cancelLatestDismissal()
        refresh()
    }

    func beginWaiting() {
        guard state == .composing else { return }
        hasStopOwnership = false
        interruptSubmitted = false
        isStopEnabled = false
        state = .waiting
    }

    @discardableResult
    func resumeFromWaiting() -> Bool {
        guard state == .waiting else { return false }
        resetStopState()
        state = .composing
        return true
    }

    func setStopAvailable(_ available: Bool) {
        guard state == .waiting else { return }
        hasStopOwnership = available
        isStopEnabled = available && !interruptSubmitted
    }

    func markStopSubmitted() {
        guard state == .waiting, isStopEnabled else { return }
        interruptSubmitted = true
        isStopEnabled = false
    }

    func restoreStopAfterFailure() {
        guard state == .waiting else { return }
        interruptSubmitted = false
        isStopEnabled = hasStopOwnership
    }

    func collapse() {
        resetStopState()
        state = hasVisibleContent ? .passive : .hidden
    }

    func dispose() {
        isDisposed = true
        scheduledTransition?.cancel()
        scheduledTransition = nil
        projection = ConversationHistoryProjection()
        voiceProjection = ConversationVoiceProjection()
        voiceComposer = voiceProjection.composer
        taskID = nil
        messages = []
        liveStatus = nil
        resetStopState()
        state = .hidden
    }

    private func refresh() {
        messages = projection.visibleMessages(at: scheduler.now)
        liveStatus = projection.liveStatus

        if state != .composing, state != .waiting {
            state = hasVisibleContent ? .passive : .hidden
        }

        scheduledTransition?.cancel()
        scheduledTransition = nil
        if let date = projection.nextTransition(after: scheduler.now) {
            scheduledTransition = scheduler.schedule(at: date) { [weak self] in
                self?.refresh()
            }
        }
    }

    private var hasVisibleContent: Bool {
        !messages.isEmpty || liveStatus != nil
    }

    private func resetStopState() {
        hasStopOwnership = false
        interruptSubmitted = false
        isStopEnabled = false
    }
}

@MainActor
private final class MainConversationScheduler: ConversationScheduling {
    var now: Date { Date() }

    func schedule(
        at date: Date,
        action: @escaping @MainActor () -> Void
    ) -> any ConversationScheduleCancellation {
        let delay = max(0, date.timeIntervalSinceNow)
        let task = Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            action()
        }
        return ConversationTaskCancellation(task: task)
    }
}

@MainActor
private final class ConversationTaskCancellation: ConversationScheduleCancellation {
    private var task: Task<Void, Never>?

    init(task: Task<Void, Never>) {
        self.task = task
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}
