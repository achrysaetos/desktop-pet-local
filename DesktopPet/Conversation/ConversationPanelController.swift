import AppKit
import Combine
import SwiftUI

@MainActor
protocol CharacterConversationControlling: AnyObject {
    func activateFromCharacter()
    func collapse()
    func setAnchor(characterFrame: NSRect, visibleFrame: NSRect)
    func dispose()
}

@MainActor
final class ConversationPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override init(
        contentRect: NSRect,
        styleMask style: NSWindow.StyleMask,
        backing backingStoreType: NSWindow.BackingStoreType,
        defer flag: Bool
    ) {
        super.init(
            contentRect: contentRect,
            styleMask: style,
            backing: backingStoreType,
            defer: flag
        )
        level = .floating
        isOpaque = false
        backgroundColor = .clear
    }
}

enum ConversationPanelRefocusPolicy {
    static func shouldRefocus(
        surfaceState: ConversationSurfaceState,
        panelIsKey: Bool,
        submittedTaskID: String?,
        currentTaskID: String?,
        hasAttention: Bool,
        isDisposed: Bool
    ) -> Bool {
        surfaceState == .waiting
            && panelIsKey
            && submittedTaskID != nil
            && submittedTaskID == currentTaskID
            && !hasAttention
            && !isDisposed
    }
}

enum ConversationPanelSubmissionPolicy {
    static func shouldLeaveWaiting(
        sendResult: Bool?,
        hasDraft: Bool,
        isSubmitting: Bool,
        isTurnActive: Bool
    ) -> Bool {
        guard let sendResult, !isSubmitting else { return false }
        return sendResult ? !isTurnActive : hasDraft
    }
}

enum ConversationPanelActivationPolicy {
    static func shouldRestoreWaiting(
        hasCurrentTask: Bool,
        canSteer: Bool
    ) -> Bool {
        hasCurrentTask && canSteer
    }
}

enum ConversationPanelFocusLossPolicy {
    static func shouldCollapse(
        surfaceState: ConversationSurfaceState,
        voiceBlocksTyping: Bool
    ) -> Bool {
        surfaceState == .composing && !voiceBlocksTyping
    }
}

struct ConversationPanelSurfaceSnapshot: Equatable {
    let state: ConversationSurfaceState
    let isStopEnabled: Bool
    let latestReplyIsDismissing: Bool
    let showsComposerInteraction: Bool
    let hasBubbleContent: Bool
}

@MainActor
final class ConversationPanelController: NSObject, CharacterConversationControlling {
    static let preferredWidth = PetSurfaceMetrics.width
    static let maximumHeight = PetSurfaceMetrics.maximumHeight

    private let session: PetSession
    private let model: ConversationSurfaceModel
    private let accessibilityAnnouncer: any ConversationAccessibilityAnnouncing
    private let panelState = ConversationPanelViewState()
    private var accessibilityAnnouncementTracker =
        ConversationAccessibilityAnnouncementTracker()

    private var panel: ConversationPanel!
    private var hostingController: NSHostingController<ConversationSurfaceView>!
    private var anchor: (characterFrame: NSRect, visibleFrame: NSRect)?
    private var cancellables: Set<AnyCancellable> = []
    private var submissionTask: Task<Void, Never>?
    private var stopTask: Task<Void, Never>?
    private var waitingTaskID: String?
    private var composerFocusTaskID: String?
    private var submissionResult: Bool?
    private var submissionGeneration = 0
    private var submittedInterrupt: (taskID: String, turnID: String)?
    private var observedTaskID: String?
    private var hasScrollableReply = false
    private var disposed = false

    init(
        session: PetSession,
        accessibilityAnnouncer: any ConversationAccessibilityAnnouncing =
            SystemConversationAccessibilityAnnouncer()
    ) {
        self.session = session
        self.accessibilityAnnouncer = accessibilityAnnouncer
        model = ConversationSurfaceModel()
        observedTaskID = session.presentationState.taskID
        super.init()

        configurePanel()
        model.consume(session.presentationState, responseText: { [weak session] in
            session?.responseText ?? ""
        })
        model.consumeVoice(session.liveVoice.presentation)
        observeState()
        updatePanelPresentation()
    }

    var surfaceSnapshot: ConversationPanelSurfaceSnapshot {
        ConversationPanelSurfaceSnapshot(
            state: model.state,
            isStopEnabled: model.isStopEnabled,
            latestReplyIsDismissing: model.messages.last?.dismissedAt != nil,
            showsComposerInteraction: model.showsComposerInteraction,
            hasBubbleContent: model.hasBubbleContent
        )
    }

    var isVisible: Bool {
        !disposed && panel?.isVisible == true
    }

    func activateFromCharacter() {
        guard !disposed, session.pendingRequests.isEmpty else {
            return
        }
        let requestedTaskID = session.threadInfo?.id
        panelState.canFocusComposer = false
        model.activate()
        restoreOwnedWaitingIfNeeded()
        updatePanelPresentation()
        NSApplication.shared.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        requestComposerFocus(requestedTaskID: requestedTaskID)
        refitAndPosition()

        DispatchQueue.main.async { [weak self] in
            guard
                let self,
                ConversationComposerFocusPolicy.isEligible(
                    surfaceState: self.model.state,
                    panelIsKey: true,
                    requestedTaskID: requestedTaskID,
                    currentTaskID: self.session.threadInfo?.id,
                    hasAttention: !self.session.pendingRequests.isEmpty,
                    isDisposed: self.disposed
                )
            else { return }
            self.panel.makeKeyAndOrderFront(nil)
            self.requestComposerFocus(requestedTaskID: requestedTaskID)
            self.refitAndPosition()
        }
    }

    func collapse() {
        guard !disposed else { return }
        collapseSurface(resignKey: true)
    }

    private func collapseSurface(resignKey: Bool) {
        waitingTaskID = nil
        submissionResult = nil
        composerFocusTaskID = nil
        panelState.canFocusComposer = false
        model.collapse()
        panel.makeFirstResponder(nil)
        if resignKey, panel.isKeyWindow {
            panel.resignKey()
        }
        updatePanelPresentation()
    }

    private func collapseFromFocusLoss() {
        guard
            !disposed,
            ConversationPanelFocusLossPolicy.shouldCollapse(
                surfaceState: model.state,
                voiceBlocksTyping: session.liveVoice.presentation.blocksTyping
            )
        else { return }
        collapseSurface(resignKey: false)
        guard !session.keepsLatestReplyVisible else { return }
        model.dismissLatestReply()
        updatePanelPresentation()
    }

    func setAnchor(characterFrame: NSRect, visibleFrame: NSRect) {
        guard !disposed else { return }
        anchor = (characterFrame, visibleFrame)
        refitAndPosition()
    }

    func dispose() {
        guard !disposed else { return }
        disposed = true
        submissionTask?.cancel()
        submissionTask = nil
        stopTask?.cancel()
        stopTask = nil
        waitingTaskID = nil
        composerFocusTaskID = nil
        submittedInterrupt = nil
        panelState.canFocusComposer = false
        cancellables.removeAll()
        model.dispose()
        panel.makeFirstResponder(nil)
        panel.orderOut(nil)
        hostingController = nil
        panel = nil
    }

    private func configurePanel() {
        panel = ConversationPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.preferredWidth, height: 80),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .utilityWindow

        let rootView = ConversationSurfaceView(
            session: session,
            liveVoice: session.liveVoice,
            model: model,
            panelState: panelState,
            onSubmit: { [weak self] action in self?.submit(action) },
            onStop: { [weak self] in _ = self?.stopCurrentTurn() },
            onCollapse: { [weak self] in self?.collapse() },
            onContentSizeChange: { [weak self] in
                DispatchQueue.main.async { self?.refitAndPosition() }
            },
            onScrollableContentChange: { [weak self] hasOverflow in
                self?.setScrollableReply(hasOverflow)
            }
        )
        hostingController = NSHostingController(rootView: rootView)
        hostingController.view.wantsLayer = true
        hostingController.view.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentViewController = hostingController
    }

    private func observeState() {
        session.$pendingRequests
            .map { !$0.isEmpty }
            .removeDuplicates()
            .sink { [weak self] hasPendingRequest in
                guard hasPendingRequest else { return }
                self?.collapse()
            }
            .store(in: &cancellables)

        session.$presentationState
            .throttle(for: .milliseconds(250), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] presentation in
                guard let self, !self.disposed else { return }
                guard presentation.taskID == self.observedTaskID else { return }
                self.model.consume(presentation, responseText: { [weak self] in
                    self?.session.responseText ?? ""
                })
            }
            .store(in: &cancellables)

        session.$presentationState
            .sink { [weak self] presentation in
                guard let self, !self.disposed else { return }
                guard presentation.taskID != self.observedTaskID else { return }
                self.observedTaskID = presentation.taskID
                self.model.consume(presentation, responseText: { [weak session] in
                    session?.responseText ?? ""
                })
            }
            .store(in: &cancellables)

        let authoritativeWaitingChanges: [AnyPublisher<Void, Never>] = [
            session.$isSubmittingInput.map { _ in () }.eraseToAnyPublisher(),
            session.$petOwnedTurnID.map { _ in () }.eraseToAnyPublisher(),
            session.$isTurnActive.map { _ in () }.eraseToAnyPublisher(),
            session.$threadInfo.map { _ in () }.eraseToAnyPublisher(),
            session.$lastError.map { _ in () }.eraseToAnyPublisher(),
        ]
        Publishers.MergeMany(authoritativeWaitingChanges)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                self?.clearSubmittedInterruptIfStale()
                self?.reconcileWaitingState()
                self?.invalidateComposerFocusIfNeeded()
            }
            .store(in: &cancellables)

        session.$keepsLatestReplyVisible
            .sink { [weak self] keepsLatestReplyVisible in
                guard let self, !self.disposed, keepsLatestReplyVisible else { return }
                self.model.restoreLatestReply()
                self.updatePanelPresentation()
            }
            .store(in: &cancellables)

        model.$state
            .combineLatest(model.$messages)
            .sink { [weak self] state, messages in
                guard let self, !self.disposed else { return }
                for message in self.accessibilityAnnouncementTracker
                    .newAnnouncements(in: messages)
                {
                    self.accessibilityAnnouncer.announce(message)
                }
                self.updatePanelPresentation(for: state)
            }
            .store(in: &cancellables)

        model.$liveStatus
            .sink { [weak self] status in
                guard let self, !self.disposed else { return }
                if let status {
                    for message in self.accessibilityAnnouncementTracker
                        .newAnnouncements(in: [status])
                    {
                        self.accessibilityAnnouncer.announce(message)
                    }
                }
                self.updatePanelPresentation()
            }
            .store(in: &cancellables)

        session.liveVoice.$presentation
            .sink { [weak self] presentation in
                guard let self, !self.disposed else { return }
                self.model.consumeVoice(presentation)
                self.updatePanelPresentation()
                self.refitAndPosition()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(
            for: NSWindow.didResignKeyNotification,
            object: panel
        )
        .sink { [weak self] _ in
            self?.collapseFromFocusLoss()
        }
        .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)
            .sink { [weak self] _ in
                self?.collapseFromFocusLoss()
            }
            .store(in: &cancellables)

        NSWorkspace.shared.notificationCenter.publisher(
            for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification
        )
        .sink { [weak self] _ in
            guard let self, !self.disposed else { return }
            let rootView = self.hostingController.rootView
            self.hostingController.rootView = rootView
            self.refitAndPosition()
        }
        .store(in: &cancellables)
    }

    private func submit(_ action: ConversationSurfaceAction) {
        guard
            !disposed,
            action == .send,
            let taskID = session.threadInfo?.id
        else { return }
        let draft = session.composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !draft.isEmpty else { return }
        model.beginWaiting()
        guard model.state == .waiting else { return }
        waitingTaskID = taskID
        submissionResult = nil
        submissionGeneration &+= 1
        let generation = submissionGeneration
        model.setStopAvailable(session.canSteer)
        updatePanelPresentation()
        refitAndPosition()

        submissionTask?.cancel()
        let session = session
        submissionTask = Task { @MainActor [weak self, session] in
            let sendResult = await session.send()
            guard
                !Task.isCancelled,
                let self,
                !self.disposed,
                generation == self.submissionGeneration
            else { return }
            self.submissionResult = sendResult
            self.reconcileWaitingState()
        }
    }

    @discardableResult
    func stopCurrentTurn() -> Task<Void, Never>? {
        guard
            !disposed,
            model.state == .waiting,
            model.isStopEnabled,
            session.canSteer,
            let taskID = session.threadInfo?.id,
            let turnID = session.petOwnedTurnID
        else { return nil }
        model.markStopSubmitted()
        let interrupt = (taskID: taskID, turnID: turnID)
        submittedInterrupt = interrupt
        stopTask?.cancel()
        let session = session
        let task = Task { @MainActor [weak self, session] in
            let submitted = await session.stop()
            guard
                !Task.isCancelled,
                let self,
                !self.disposed
            else { return }
            if
                !submitted,
                self.submittedInterrupt?.taskID == interrupt.taskID,
                self.submittedInterrupt?.turnID == interrupt.turnID
            {
                self.submittedInterrupt = nil
                if self.model.state == .waiting {
                    self.model.restoreStopAfterFailure()
                }
            }
            self.reconcileWaitingState()
        }
        stopTask = task
        return task
    }

    private func restoreOwnedWaitingIfNeeded() {
        guard
            ConversationPanelActivationPolicy.shouldRestoreWaiting(
                hasCurrentTask: session.threadInfo != nil,
                canSteer: session.canSteer
            ),
            let taskID = session.threadInfo?.id,
            let turnID = session.petOwnedTurnID
        else { return }

        if model.state != .waiting {
            model.beginWaiting()
        }
        guard model.state == .waiting else { return }

        waitingTaskID = taskID
        submissionResult = true
        model.setStopAvailable(session.canSteer)
        if submittedInterrupt?.taskID == taskID, submittedInterrupt?.turnID == turnID {
            model.markStopSubmitted()
        }
    }

    private func clearSubmittedInterruptIfStale() {
        guard let submittedInterrupt else { return }
        guard
            submittedInterrupt.taskID == session.threadInfo?.id,
            submittedInterrupt.turnID == session.petOwnedTurnID
        else {
            self.submittedInterrupt = nil
            return
        }
    }

    private func reconcileWaitingState() {
        guard !disposed, model.state == .waiting else { return }
        guard waitingTaskID == session.threadInfo?.id else {
            collapse()
            return
        }
        guard session.pendingRequests.isEmpty else {
            collapse()
            return
        }

        model.setStopAvailable(session.canSteer)
        let hasDraft = !session.composerText
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
        guard ConversationPanelSubmissionPolicy.shouldLeaveWaiting(
            sendResult: submissionResult,
            hasDraft: hasDraft,
            isSubmitting: session.isSubmittingInput,
            isTurnActive: session.isTurnActive
        ) else { return }

        let shouldRefocus = ConversationPanelRefocusPolicy.shouldRefocus(
            surfaceState: model.state,
            panelIsKey: panel.isKeyWindow,
            submittedTaskID: waitingTaskID,
            currentTaskID: session.threadInfo?.id,
            hasAttention: !session.pendingRequests.isEmpty,
            isDisposed: disposed
        )
        let completedTaskID = waitingTaskID
        waitingTaskID = nil
        submissionResult = nil

        guard shouldRefocus, model.resumeFromWaiting() else {
            model.collapse()
            updatePanelPresentation()
            return
        }

        updatePanelPresentation()
        requestComposerFocus(requestedTaskID: completedTaskID)
        refitAndPosition()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard
                !self.disposed,
                self.model.state == .composing,
                self.panel.isKeyWindow,
                completedTaskID == self.session.threadInfo?.id,
                self.session.pendingRequests.isEmpty
            else { return }
            self.requestComposerFocus(requestedTaskID: completedTaskID)
        }
    }

    private func requestComposerFocus(requestedTaskID: String?) {
        let canFocus = ConversationComposerFocusPolicy.isEligible(
            surfaceState: model.state,
            panelIsKey: panel.isKeyWindow,
            requestedTaskID: requestedTaskID,
            currentTaskID: session.threadInfo?.id,
            hasAttention: !session.pendingRequests.isEmpty,
            isDisposed: disposed
        )
        panelState.canFocusComposer = canFocus
        guard canFocus else {
            composerFocusTaskID = nil
            return
        }
        composerFocusTaskID = requestedTaskID
        panelState.focusRequest &+= 1
        refitAndPosition()
    }

    private func invalidateComposerFocusIfNeeded() {
        guard panelState.canFocusComposer else { return }
        let remainsEligible = ConversationComposerFocusPolicy.isEligible(
            surfaceState: model.state,
            panelIsKey: panel.isKeyWindow,
            requestedTaskID: composerFocusTaskID,
            currentTaskID: session.threadInfo?.id,
            hasAttention: !session.pendingRequests.isEmpty,
            isDisposed: disposed
        )
        guard !remainsEligible else { return }
        composerFocusTaskID = nil
        panelState.canFocusComposer = false
    }

    private func updatePanelPresentation() {
        updatePanelPresentation(for: model.state)
    }

    private func updatePanelPresentation(
        for state: ConversationSurfaceState
    ) {
        guard !disposed, panel != nil else { return }
        switch state {
        case .hidden:
            composerFocusTaskID = nil
            panelState.canFocusComposer = false
            panel.makeFirstResponder(nil)
            panel.orderOut(nil)
        case .passive:
            composerFocusTaskID = nil
            panelState.canFocusComposer = false
            refitAndPosition()
            updatePassiveMouseEventHandling(for: state)
            panel.orderFrontRegardless()
        case .composing:
            panel.ignoresMouseEvents = false
            refitAndPosition()
            if !panel.isVisible {
                panel.orderFrontRegardless()
            }
        case .waiting:
            composerFocusTaskID = nil
            panelState.canFocusComposer = false
            panel.ignoresMouseEvents = false
            refitAndPosition()
            if !panel.isVisible {
                panel.orderFrontRegardless()
            }
        }
    }

    private func updatePassiveMouseEventHandling(
        for state: ConversationSurfaceState? = nil
    ) {
        let state = state ?? model.state
        panel.ignoresMouseEvents =
            !hasScrollableReply
            && !model.showsComposerInteraction(in: state)
    }

    private func setScrollableReply(_ hasOverflow: Bool) {
        guard !disposed, hasScrollableReply != hasOverflow else { return }
        hasScrollableReply = hasOverflow
        if model.state == .passive {
            updatePassiveMouseEventHandling()
        }
    }

    private func refitAndPosition() {
        guard !disposed, panel != nil, hostingController != nil else { return }
        hostingController.view.layoutSubtreeIfNeeded()
        let fitting = hostingController.view.fittingSize
        let size = NSSize(
            width: Self.preferredWidth,
            height: min(
                max(fitting.height, PetSurfaceMetrics.minimumHeight),
                Self.maximumHeight
            )
        )

        if let anchor {
            let placement = CharacterPlacement.conversationPlacement(
                surfaceSize: size,
                characterFrame: anchor.characterFrame,
                visibleFrame: anchor.visibleFrame
            )
            panelState.side = placement.side
            panel.setFrame(placement.frame, display: panel.isVisible)
        } else {
            panel.setContentSize(size)
        }
    }
}
