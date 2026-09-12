import AppKit
import Combine

enum CharacterRendererSurface: Equatable, Sendable {
    case nativeFallback
    case webView

    init(status: CharacterWebViewHostStatus) {
        self = status == .ready ? .webView : .nativeFallback
    }
}

struct CharacterRenderPolicyInputs: Equatable, Sendable {
    var isPaused: Bool
    var isScreenAsleep: Bool
    var isCharacterOccluded: Bool
    var hasActiveTool: Bool
    var hasAttention: Bool
    var hasDirectInteraction: Bool
    var health: PetPresentationHealth

    var policy: CharacterRenderPolicy {
        if isPaused || isScreenAsleep || isCharacterOccluded {
            return .suspended
        }
        if
            hasActiveTool
                || hasAttention
                || hasDirectInteraction
                || health == .working
                || health == .needsApproval
                || health == .needsInput
                || health == .needsAttention
        {
            return .active
        }
        return .idle
    }
}

enum CharacterRenderLifecycleEvent: Equatable, Sendable {
    case screenSleep
    case screenWake
    case occlusionChanged(isVisible: Bool)
    case pointerPresenceChanged(Bool)
    case pointerPressChanged(Bool)

    init?(workspaceNotificationName: Notification.Name) {
        switch workspaceNotificationName {
        case NSWorkspace.screensDidSleepNotification:
            self = .screenSleep
        case NSWorkspace.screensDidWakeNotification:
            self = .screenWake
        default:
            return nil
        }
    }
}

struct CharacterRenderLifecycleState: Equatable, Sendable {
    private(set) var isScreenAsleep = false
    private(set) var isCharacterOccluded = false
    private var isPointerPresent = false
    private var isPointerPressed = false

    var hasDirectInteraction: Bool {
        isPointerPresent || isPointerPressed
    }

    mutating func apply(_ event: CharacterRenderLifecycleEvent) -> Bool {
        let previous = self
        switch event {
        case .screenSleep:
            isScreenAsleep = true
            isPointerPresent = false
            isPointerPressed = false
        case .screenWake:
            isScreenAsleep = false
        case let .occlusionChanged(isVisible):
            isCharacterOccluded = !isVisible
            if !isVisible {
                isPointerPresent = false
                isPointerPressed = false
            }
        case let .pointerPresenceChanged(isPresent):
            isPointerPresent = isPresent
        case let .pointerPressChanged(isPressed):
            isPointerPressed = isPressed
        }
        return self != previous
    }
}

@MainActor
final class CharacterCoordinator: NSObject {
    private let session: PetSession
    private let attentionPanelController: AttentionPanelController
    private let preferencesStore: any CharacterPreferencesStoring
    private let bundle: Bundle

    private var preferences: CharacterPreferences
    private var rendererStatus: CharacterWebViewHostStatus = .loading
    private var webViewHost: CharacterWebViewHost?
    private var hostRecreationFailed = false
    private var characterPanel: CharacterPanel!
    private var interactionPanel: CharacterInteractionPanel!
    private var conversationController: (any CharacterConversationControlling)?
    private var stateAdapter: CharacterStateAdapter!
    private var statusItem: NSStatusItem?
    private var menuController: DesktopPetMenuController?
    private var cancellables: Set<AnyCancellable> = []
    private var disposed = false
    private var renderLifecycle = CharacterRenderLifecycleState()
    private var dancing = false
    private lazy var nativeFallbackView = CharacterNativeFallbackView(frame: .zero)

    private var isRetryAvailable: Bool {
        webViewHost != nil
            || (!hostRecreationFailed && CharacterWebViewHost.resourceURL(in: bundle) != nil)
    }

    init(
        session: PetSession,
        attentionPanelController: AttentionPanelController,
        preferencesStore: any CharacterPreferencesStoring =
            UserDefaultsCharacterPreferencesStore(),
        legacyPositionStore: any CharacterLegacyPositionStoring =
            UserDefaultsCharacterLegacyPositionStore(),
        bundle: Bundle = .main
    ) {
        self.session = session
        self.attentionPanelController = attentionPanelController
        self.preferencesStore = preferencesStore
        self.bundle = bundle

        let screens = NSScreen.screens.map(\.characterGeometry)
        let loaded = preferencesStore.load()
        preferences = CharacterPreferencesMigration.loadAndMigrate(
            store: preferencesStore,
            legacy: legacyPositionStore,
            characterSize: loaded.scale.windowSize,
            screens: screens,
            mainScreenNumber: NSScreen.main?.characterGeometry.number
        )
        if preferences.resetLaunchControls() {
            _ = preferencesStore.save(preferences)
        }
        super.init()
        session.liveVoice.setPreferredPersona(
            preferences.avatar.liveVoicePersona
        )
        configureShell()
    }

    static func snapshotConfiguration(
        preferences: CharacterPreferences,
        systemReducedMotion: Bool,
        renderPolicy: CharacterRenderPolicy,
        dancing: Bool
    ) -> CharacterSnapshotConfiguration {
        CharacterSnapshotConfiguration(
            reducedMotion: preferences.forceReducedMotion || systemReducedMotion,
            renderPolicy: renderPolicy,
            avatar: preferences.avatar,
            scale: preferences.scale,
            dancing: dancing
        )
    }

    func dispose() {
        guard !disposed else { return }
        disposed = true
        cancellables.removeAll()
        stateAdapter?.dispose()
        stateAdapter = nil
        conversationController?.dispose()
        conversationController = nil
        interactionPanel?.interactionOverlay.delegate = nil
        if let interactionPanel {
            characterPanel?.removeChildWindow(interactionPanel)
            interactionPanel.close()
        }
        interactionPanel = nil
        webViewHost?.dispose()
        webViewHost = nil
        session.liveVoice.installMediaMount(nil)
        characterPanel?.close()
        characterPanel = nil
        statusItem?.menu = nil
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
        }
        statusItem = nil
        menuController = nil
        attentionPanelController.dispose()
    }

    private func configureShell() {
        let frame = resolvedCharacterFrame()
        let host = CharacterWebViewHost(frame: .zero, bundle: bundle)
        webViewHost = host
        rendererStatus = host == nil ? .fallback : .loading

        if let host {
            host.delegate = self
        }

        characterPanel = CharacterPanel(frame: frame, rendererView: nativeFallbackView)
        session.liveVoice.installMediaMount(characterPanel)
        interactionPanel = CharacterInteractionPanel(
            rendererFrame: frame,
            clickThrough: preferences.clickThrough
        )
        interactionPanel.interactionOverlay.delegate = self
        characterPanel.addChildWindow(interactionPanel, ordered: .above)
        conversationController = ConversationPanelController(session: session)
        positionConversationPanel()
        positionAttentionPanel()

        stateAdapter = CharacterStateAdapter(
            onSnapshot: { [weak self] snapshot in
                self?.webViewHost?.replaceSnapshot(snapshot)
            },
            onEvent: { [weak self] event in
                self?.webViewHost?.enqueue(event)
            }
        )
        stateAdapter.hydrate(
            presentation: session.presentationState,
            liveAssistantSpeaking: session.liveVoice.presentation.assistantIsSpeaking,
            configuration: currentSnapshotConfiguration()
        )

        configureStatusItem()
        observeState()
        characterPanel.orderFrontRegardless()
        updateCharacterOcclusion()
    }

    private func observeState() {
        let workspaceNotifications = NSWorkspace.shared.notificationCenter

        session.$presentationState
            .dropFirst()
            .sink { [weak self] presentation in
                guard let self, !self.disposed else { return }
                self.stateAdapter.update(
                    presentation: presentation,
                    liveAssistantSpeaking:
                        self.session.liveVoice.presentation.assistantIsSpeaking,
                    configuration: self.currentSnapshotConfiguration()
                )
            }
            .store(in: &cancellables)

        session.liveVoice.$presentation
            .map(\.assistantIsSpeaking)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] assistantIsSpeaking in
                guard let self, !self.disposed else { return }
                self.stateAdapter.update(
                    presentation: self.session.presentationState,
                    liveAssistantSpeaking: assistantIsSpeaking,
                    configuration: self.currentSnapshotConfiguration()
                )
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(
            for: NSApplication.didChangeScreenParametersNotification
        )
        .sink { [weak self] _ in
            self?.repositionCharacter()
        }
        .store(in: &cancellables)

        workspaceNotifications.publisher(
            for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification
        )
        .sink { [weak self] _ in
            self?.publishCurrentState()
        }
        .store(in: &cancellables)

        workspaceNotifications.publisher(for: NSWorkspace.screensDidSleepNotification)
            .merge(
                with: workspaceNotifications.publisher(
                    for: NSWorkspace.screensDidWakeNotification
                )
            )
            .compactMap {
                CharacterRenderLifecycleEvent(workspaceNotificationName: $0.name)
            }
            .sink { [weak self] event in
                self?.applyRenderLifecycle(event)
            }
            .store(in: &cancellables)

        workspaceNotifications.publisher(for: NSWorkspace.willSleepNotification)
            .sink { [weak self] _ in
                self?.session.liveVoice.end(reason: .systemSleep)
            }
            .store(in: &cancellables)

        workspaceNotifications.publisher(
            for: NSWorkspace.sessionDidResignActiveNotification
        )
            .sink { [weak self] _ in
                self?.session.liveVoice.end(reason: .sessionLock)
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(
            for: NSWindow.didChangeOcclusionStateNotification,
            object: characterPanel
        )
        .sink { [weak self] _ in
            self?.updateCharacterOcclusion()
        }
        .store(in: &cancellables)
    }

    private func configureStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(
            systemSymbolName: "pawprint.fill",
            accessibilityDescription: "Desktop Pet"
        )
        item.button?.toolTip = "Desktop Pet"

        let controller = DesktopPetMenuController(
            snapshotProvider: { [weak self] in
                self?.makeMenuSnapshot()
            },
            commandHandler: { [weak self] command in
                self?.handleMenuCommand(command)
            }
        )
        item.menu = controller.menu
        menuController = controller
        statusItem = item
    }

    private func makeMenuSnapshot() -> DesktopPetMenuSnapshot {
        let effectiveReducedMotion =
            preferences.forceReducedMotion
            || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let reconnectVisible: Bool
        switch session.connectionState {
        case .disconnected, .failed:
            reconnectVisible = true
        case .connecting, .connected:
            reconnectVisible = false
        }

        return DesktopPetMenuSnapshot(
            pendingRequestCount: session.pendingRequests.count,
            reconnectVisible: reconnectVisible,
            reconnectEnabled: !session.isTurnActive && !session.isSubmittingInput,
            voiceControls: ConversationLiveVoiceControlPolicy.activeControls(
                presentation: session.liveVoice.presentation,
                eligibility: session.voiceStartEligibility
            ),
            task: .init(
                chooseFolderEnabled: session.canChangeSelection,
                recentTasks: session.recentThreads.map {
                    .init(id: $0.id, title: recentThreadTitle($0))
                },
                recentTasksEnabled:
                    !session.recentThreads.isEmpty && session.canChangeSelection,
                newTaskEnabled:
                    session.threadInfo != nil && session.canChangeSelection,
                models: session.modelOptions.map {
                    .init(
                        id: $0.model,
                        title: $0.displayName.isEmpty ? $0.model : $0.displayName
                    )
                },
                selectedModelID: session.pendingOverrides.model,
                modelSelectionEnabled:
                    session.threadInfo != nil && !session.isSubmittingInput,
                selectedReviewer: session.pendingOverrides.approvalsReviewer,
                reviewerSelectionEnabled:
                    session.threadInfo != nil
                    && !session.isSubmittingInput
                    && session.canOverrideReviewer,
                keepsLatestReplyVisible: session.keepsLatestReplyVisible
            ),
            character: .init(
                avatar: preferences.avatar,
                scale: preferences.scale,
                clickThrough: preferences.clickThrough,
                pausedAnimations: preferences.pausedAnimations,
                forceReducedMotion: preferences.forceReducedMotion,
                dancing: dancing,
                effectiveReducedMotion: effectiveReducedMotion,
                canRetry: rendererStatus == .fallback && isRetryAvailable
            ),
            diagnostics: .init(
                connection: connectionLabel,
                codexVersion: session.connectionInfo?.codexVersion,
                codexHome: session.connectionInfo?.codexHome,
                workspace: session.threadInfo?.cwd ?? session.selectedFolderPath,
                effectiveModel: session.effectiveModel ?? "Codex Default",
                sandbox: session.threadInfo?.sandbox,
                approvalPolicy: session.threadInfo?.approvalPolicy,
                effectiveReviewer: reviewerLabel(session.effectiveReviewer),
                connectionWarning: session.connectionInfo?.warning,
                discoveryWarning: session.discoveryWarning,
                error: session.lastError
            )
        )
    }

    private func handleMenuCommand(_ command: DesktopPetMenuCommand) {
        guard !disposed else { return }
        switch command {
        case .openConversation:
            conversationController?.activateFromCharacter()
        case .showAttention:
            guard !session.pendingRequests.isEmpty else { return }
            conversationController?.collapse()
            positionAttentionPanel()
            attentionPanelController.focusPendingRequest()
        case .reconnect:
            let session = session
            Task { await session.reconnect() }
        case .chooseFolder:
            chooseFolder()
        case let .resumeRecentThread(id):
            guard let thread = session.recentThreads.first(where: { $0.id == id }) else {
                return
            }
            let session = session
            Task { await session.resumeRecentThread(thread) }
        case .newTask:
            let session = session
            Task { await session.newTask() }
        case let .selectModel(model):
            session.selectModel(model)
        case let .selectReviewer(reviewer):
            session.selectReviewer(reviewer)
        case let .setKeepsLatestReplyVisible(enabled):
            session.setKeepsLatestReplyVisible(enabled)
        case let .selectAvatar(avatar):
            selectAvatar(avatar)
        case let .selectScale(scale):
            selectScale(scale)
        case let .setClickThrough(enabled):
            setClickThrough(enabled)
        case let .setPausedAnimations(enabled):
            setPausedAnimations(enabled)
        case let .setReducedMotion(enabled):
            setReducedMotion(enabled)
        case let .setDancing(enabled):
            setDancing(enabled)
        case .resetPosition:
            resetPosition()
        case .retryCharacter:
            retryCharacter()
        case let .voice(action):
            switch action {
            case .start, .retry:
                _ = session.startVoice()
            case .mute, .unmute:
                session.toggleVoiceMute()
            case .end:
                session.endVoice()
            }
        case .copyDiagnostics:
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(makeMenuSnapshot().diagnostics.text, forType: .string)
        case .quit:
            NSApplication.shared.terminate(nil)
        }
    }

    private var connectionLabel: String {
        switch session.connectionState {
        case .disconnected:
            "Disconnected"
        case .connecting:
            "Connecting…"
        case .connected:
            "Connected"
        case .failed:
            "Failed"
        }
    }

    private func reviewerLabel(_ reviewer: ApprovalsReviewer?) -> String? {
        switch reviewer {
        case .user:
            "Ask me"
        case .autoReview:
            "Auto-review"
        case nil:
            nil
        }
    }

    private func recentThreadTitle(_ thread: ThreadSummary) -> String {
        if let name = thread.name?.trimmingCharacters(in: .whitespacesAndNewlines),
           !name.isEmpty
        {
            return name
        }
        let preview = thread.preview.trimmingCharacters(in: .whitespacesAndNewlines)
        return preview.isEmpty ? thread.id : preview
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Select Folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let session = session
        Task { await session.selectFolder(url) }
    }

    private func currentSnapshotConfiguration() -> CharacterSnapshotConfiguration {
        let presentation = session.presentationState
        let renderPolicy = CharacterRenderPolicyInputs(
            isPaused: preferences.pausedAnimations,
            isScreenAsleep: renderLifecycle.isScreenAsleep,
            isCharacterOccluded: renderLifecycle.isCharacterOccluded,
            hasActiveTool: presentation.activeToolCount > 0,
            hasAttention: !presentation.pendingAttentionRequests.isEmpty,
            hasDirectInteraction: renderLifecycle.hasDirectInteraction,
            health: presentation.health
        ).policy
        return Self.snapshotConfiguration(
            preferences: preferences,
            systemReducedMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
            renderPolicy: renderPolicy,
            dancing: dancing
        )
    }

    private func publishCurrentState() {
        publishCurrentConfiguration()
    }

    private func applyRenderLifecycle(_ event: CharacterRenderLifecycleEvent) {
        guard !disposed, renderLifecycle.apply(event) else { return }
        publishCurrentConfiguration()
    }

    private func updateCharacterOcclusion() {
        guard characterPanel != nil else { return }
        applyRenderLifecycle(
            .occlusionChanged(isVisible: characterPanel.occlusionState.contains(.visible))
        )
    }

    private func publishCurrentConfiguration() {
        guard !disposed else { return }
        stateAdapter.update(
            presentation: session.presentationState,
            liveAssistantSpeaking: session.liveVoice.presentation.assistantIsSpeaking,
            configuration: currentSnapshotConfiguration()
        )
    }

    private func persistPreferences() {
        _ = preferencesStore.save(preferences)
    }

    private func resolvedCharacterFrame() -> NSRect {
        let screens = NSScreen.screens.map(\.characterGeometry)
        if let placement = CharacterPlacement.characterFrame(
            preferences: preferences,
            currentFrame: characterPanel?.frame,
            screens: screens,
            mainScreenNumber: NSScreen.main?.characterGeometry.number
        ) {
            return placement.frame
        }
        let visibleFrame = NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        return NSRect(
            origin: CharacterPlacement.resetOrigin(
                size: preferences.scale.windowSize,
                in: visibleFrame
            ),
            size: preferences.scale.windowSize
        )
    }

    private func repositionCharacter() {
        guard !disposed else { return }
        characterPanel.setFrame(resolvedCharacterFrame(), display: true)
        interactionPanel.align(to: characterPanel.frame)
        saveCharacterPosition()
        positionConversationPanel()
        positionAttentionPanel()
    }

    private func moveCharacter(by delta: NSPoint) {
        let proposed = characterPanel.frame.offsetBy(dx: delta.x, dy: delta.y)
        let screens = NSScreen.screens.map(\.characterGeometry)
        guard let screen = CharacterPlacement.resolveScreen(
            savedNumber: nil,
            referenceFrame: proposed,
            screens: screens,
            mainScreenNumber: NSScreen.main?.characterGeometry.number
        ) else { return }
        let origin = CharacterPlacement.clampedOrigin(
            proposed.origin,
            size: proposed.size,
            in: screen.visibleFrame
        )
        characterPanel.setFrameOrigin(origin)
        saveCharacterPosition(on: screen)
        positionConversationPanel(on: screen)
        positionAttentionPanel(on: screen)
    }

    private func saveCharacterPosition(on knownScreen: CharacterScreenGeometry? = nil) {
        let screens = NSScreen.screens.map(\.characterGeometry)
        let screen = knownScreen ?? CharacterPlacement.resolveScreen(
            savedNumber: nil,
            referenceFrame: characterPanel.frame,
            screens: screens,
            mainScreenNumber: NSScreen.main?.characterGeometry.number
        )
        guard
            let screen,
            let position = CharacterPlacement.normalizedPosition(
                for: characterPanel.frame.origin,
                size: characterPanel.frame.size,
                in: screen.visibleFrame
            )
        else { return }
        preferences.position = position
        preferences.screenNumber = screen.number
        persistPreferences()
    }

    private func positionAttentionPanel(
        on knownScreen: CharacterScreenGeometry? = nil
    ) {
        let screens = NSScreen.screens.map(\.characterGeometry)
        let screen = knownScreen ?? CharacterPlacement.resolveScreen(
            savedNumber: nil,
            referenceFrame: characterPanel.frame,
            screens: screens,
            mainScreenNumber: NSScreen.main?.characterGeometry.number
        )
        guard let screen else { return }
        attentionPanelController.setAnchor(
            characterFrame: characterPanel.frame,
            visibleFrame: screen.visibleFrame
        )
    }

    private func positionConversationPanel(
        on knownScreen: CharacterScreenGeometry? = nil
    ) {
        let screens = NSScreen.screens.map(\.characterGeometry)
        let screen = knownScreen ?? CharacterPlacement.resolveScreen(
            savedNumber: nil,
            referenceFrame: characterPanel.frame,
            screens: screens,
            mainScreenNumber: NSScreen.main?.characterGeometry.number
        )
        guard let screen else { return }
        conversationController?.setAnchor(
            characterFrame: characterPanel.frame,
            visibleFrame: screen.visibleFrame
        )
    }

    private func setClickThrough(_ enabled: Bool) {
        guard preferences.clickThrough != enabled else { return }
        preferences.clickThrough = enabled
        interactionPanel.setClickThrough(enabled)
        persistPreferences()
    }

    private func setPausedAnimations(_ enabled: Bool) {
        guard preferences.pausedAnimations != enabled else { return }
        preferences.pausedAnimations = enabled
        persistPreferences()
        publishCurrentState()
    }

    private func setReducedMotion(_ enabled: Bool) {
        guard preferences.forceReducedMotion != enabled else { return }
        preferences.forceReducedMotion = enabled
        persistPreferences()
        publishCurrentState()
    }

    private func selectAvatar(_ avatar: CharacterAvatar) {
        guard preferences.avatar != avatar else { return }
        preferences.avatar = avatar
        session.liveVoice.setPreferredPersona(avatar.liveVoicePersona)
        persistPreferences()
        publishCurrentState()
    }

    private func selectScale(_ scale: CharacterScale) {
        guard preferences.scale != scale else { return }
        preferences.scale = scale
        persistPreferences()
        repositionCharacter()
        publishCurrentState()
    }

    private func setDancing(_ enabled: Bool) {
        guard dancing != enabled else { return }
        dancing = enabled
        publishCurrentState()
    }

    private func retryCharacter() {
        guard rendererStatus == .fallback, isRetryAvailable else { return }
        if let webViewHost {
            rendererStatus = .loading
            characterPanel.installRendererView(nativeFallbackView)
            webViewHost.retry()
            return
        }

        guard
            CharacterWebViewHost.resourceURL(in: bundle) != nil,
            let replacement = CharacterWebViewHost(frame: .zero, bundle: bundle)
        else {
            hostRecreationFailed = true
            rendererStatus = .fallback
            characterPanel.installRendererView(nativeFallbackView)
            return
        }
        replacement.delegate = self
        webViewHost = replacement
        hostRecreationFailed = false
        rendererStatus = .loading
        characterPanel.installRendererView(nativeFallbackView)
    }

    private func resetPosition() {
        let screens = NSScreen.screens.map(\.characterGeometry)
        guard let screen = CharacterPlacement.resolveScreen(
            savedNumber: preferences.screenNumber,
            referenceFrame: characterPanel.frame,
            screens: screens,
            mainScreenNumber: NSScreen.main?.characterGeometry.number
        ) else { return }
        characterPanel.setFrameOrigin(
            CharacterPlacement.resetOrigin(
                size: characterPanel.frame.size,
                in: screen.visibleFrame
            )
        )
        saveCharacterPosition(on: screen)
        positionConversationPanel(on: screen)
        positionAttentionPanel(on: screen)
    }
}

extension CharacterCoordinator: CharacterInteractionOverlayDelegate {
    func characterInteractionOverlayDidRequestConversation(
        _ overlay: CharacterInteractionOverlay
    ) {
        conversationController?.activateFromCharacter()
    }

    func characterInteractionOverlay(
        _ overlay: CharacterInteractionOverlay,
        didRequestMenuFor event: NSEvent
    ) {
        menuController?.presentContextMenu(for: event, in: overlay)
    }

    func characterInteractionOverlay(
        _ overlay: CharacterInteractionOverlay,
        didDragBy delta: NSPoint
    ) {
        moveCharacter(by: delta)
    }

    func characterInteractionOverlay(
        _ overlay: CharacterInteractionOverlay,
        didHoverAtScreenPoint point: NSPoint?
    ) {
        let normalized = CharacterInteractionGeometry.normalizedPointer(
            point,
            in: characterPanel.frame
        )
        applyRenderLifecycle(.pointerPresenceChanged(normalized != nil))
        webViewHost?.replacePointer(
            normalized.flatMap { CharacterPointer(x: $0.x, y: $0.y) }
        )
    }

    func characterInteractionOverlay(
        _ overlay: CharacterInteractionOverlay,
        didChangeDirectInteraction isActive: Bool
    ) {
        applyRenderLifecycle(.pointerPressChanged(isActive))
    }

}

extension CharacterCoordinator: CharacterWebViewHostDelegate {
    func characterWebViewHost(
        _ host: CharacterWebViewHost,
        didChangeStatus status: CharacterWebViewHostStatus
    ) {
        guard host === webViewHost else { return }
        rendererStatus = status
        switch CharacterRendererSurface(status: status) {
        case .webView:
            characterPanel.installRendererView(host.view)
        case .nativeFallback:
            characterPanel.installRendererView(nativeFallbackView)
        }
    }

    func characterWebViewHost(
        _ host: CharacterWebViewHost,
        didReceive message: CharacterRendererMessage
    ) {
        guard host === webViewHost else { return }
        if case .ready = message {
            stateAdapter.runtimeBecameReady(
                presentation: session.presentationState,
                liveAssistantSpeaking: session.liveVoice.presentation.assistantIsSpeaking,
                configuration: currentSnapshotConfiguration()
            )
        }
    }
}
