import AppKit
import Combine

enum LocalCharacterRenderPolicy {
    static func resolve(
        pausedAnimations: Bool,
        phase: LocalChatPresentation.Phase
    ) -> CharacterRenderPolicy {
        if pausedAnimations { return .suspended }
        switch phase {
        case .working, .streaming: return .active
        case .needsModel, .connecting, .ready, .failed: return .idle
        }
    }
}

@MainActor
final class CharacterController: NSObject {
    var onOpenConversation: (() -> Void)?
    var onRequestMenu: ((NSEvent, NSView) -> Void)?
    var onCharacterFrameChanged: ((NSRect, NSRect) -> Void)? {
        didSet {
            guard !disposed else { return }
            notifyFrameChanged()
        }
    }

    private let chat: ChatSession
    private let preferencesStore: any CharacterPreferencesStoring
    private let bundle: Bundle

    private var preferences: CharacterPreferences
    private var characterPanel: CharacterPanel!
    private var interactionPanel: CharacterInteractionPanel!
    private var webViewHost: CharacterWebViewHost?
    private var rendererStatus: CharacterWebViewHostStatus = .loading
    private var hostRecreationFailed = false
    private var adapter: LocalCharacterAdapter!
    private var cancellables: Set<AnyCancellable> = []
    private var isDancing = false
    private var disposed = false
    private lazy var nativeFallbackView = CharacterNativeFallbackView(frame: .zero)

    var avatar: CharacterAvatar { preferences.avatar }
    var scale: CharacterScale { preferences.scale }
    var clickThrough: Bool { preferences.clickThrough }
    var pausedAnimations: Bool { preferences.pausedAnimations }
    var forceReducedMotion: Bool { preferences.forceReducedMotion }
    var effectiveReducedMotion: Bool {
        preferences.forceReducedMotion
            || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
    var canRetryCharacter: Bool {
        rendererStatus == .fallback
            && (webViewHost != nil
                || (!hostRecreationFailed && CharacterWebViewHost.resourceURL(in: bundle) != nil))
    }
    var dancing: Bool { isDancing }

    init(
        chat: ChatSession,
        preferencesStore: any CharacterPreferencesStoring = UserDefaultsCharacterPreferencesStore(),
        bundle: Bundle = .main
    ) {
        self.chat = chat
        self.preferencesStore = preferencesStore
        self.bundle = bundle
        preferences = preferencesStore.load()
        if preferences.resetLaunchControls() {
            _ = preferencesStore.save(preferences)
        }
        super.init()
        configure()
    }

    func dispose() {
        guard !disposed else { return }
        disposed = true
        cancellables.removeAll()
        interactionPanel?.interactionOverlay.delegate = nil
        if let interactionPanel {
            characterPanel?.removeChildWindow(interactionPanel)
            interactionPanel.close()
        }
        interactionPanel = nil
        webViewHost?.dispose()
        webViewHost = nil
        characterPanel?.close()
        characterPanel = nil
    }

    func selectAvatar(_ avatar: CharacterAvatar) {
        guard preferences.avatar != avatar else { return }
        preferences.avatar = avatar
        persist()
        refresh()
    }

    func selectScale(_ scale: CharacterScale) {
        guard preferences.scale != scale else { return }
        preferences.scale = scale
        persist()
        repositionCharacter()
    }

    func setClickThrough(_ enabled: Bool) {
        guard preferences.clickThrough != enabled else { return }
        preferences.clickThrough = enabled
        interactionPanel.setClickThrough(enabled)
        persist()
    }

    func setPausedAnimations(_ enabled: Bool) {
        guard preferences.pausedAnimations != enabled else { return }
        preferences.pausedAnimations = enabled
        persist()
        refresh()
    }

    func setReducedMotion(_ enabled: Bool) {
        guard preferences.forceReducedMotion != enabled else { return }
        preferences.forceReducedMotion = enabled
        persist()
        refresh()
    }

    func setDancing(_ enabled: Bool) {
        guard isDancing != enabled else { return }
        isDancing = enabled
        refresh()
    }

    func resetPosition() {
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
        notifyFrameChanged(on: screen)
    }

    func retryCharacter() {
        guard rendererStatus == .fallback, canRetryCharacter else { return }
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

    private func configure() {
        let frame = resolvedCharacterFrame()
        let host = CharacterWebViewHost(frame: .zero, bundle: bundle)
        webViewHost = host
        rendererStatus = host == nil ? .fallback : .loading
        host?.delegate = self

        characterPanel = CharacterPanel(frame: frame, rendererView: nativeFallbackView)
        interactionPanel = CharacterInteractionPanel(
            rendererFrame: frame,
            clickThrough: preferences.clickThrough
        )
        interactionPanel.interactionOverlay.delegate = self
        characterPanel.addChildWindow(interactionPanel, ordered: .above)

        adapter = LocalCharacterAdapter(
            onSnapshot: { [weak self] snapshot in
                self?.webViewHost?.replaceSnapshot(snapshot)
            },
            onEvent: { [weak self] event in
                self?.webViewHost?.enqueue(event)
            }
        )
        adapter.hydrate(
            presentation: chat.presentation,
            configuration: snapshotConfiguration(phase: chat.presentation.phase)
        )
        chat.$presentation
            .dropFirst()
            .sink { [weak self] presentation in
                guard let self, !self.disposed else { return }
                self.adapter.update(
                    presentation: presentation,
                    configuration: self.snapshotConfiguration(phase: presentation.phase)
                )
            }
            .store(in: &cancellables)

        characterPanel.orderFrontRegardless()
        notifyFrameChanged()
    }

    private func snapshotConfiguration(phase: LocalChatPresentation.Phase) -> LocalCharacterConfiguration {
        LocalCharacterConfiguration(
            reducedMotion: effectiveReducedMotion,
            renderPolicy: LocalCharacterRenderPolicy.resolve(
                pausedAnimations: preferences.pausedAnimations,
                phase: phase
            ),
            avatar: preferences.avatar,
            scale: preferences.scale,
            dancing: dancing
        )
    }

    private func refresh() {
        adapter.update(
            presentation: chat.presentation,
            configuration: snapshotConfiguration(phase: chat.presentation.phase)
        )
    }

    private func persist() {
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
        notifyFrameChanged()
    }

    private func moveCharacter(by delta: NSPoint) {
        guard !disposed else { return }
        let proposed = characterPanel.frame.offsetBy(dx: delta.x, dy: delta.y)
        let screens = NSScreen.screens.map(\.characterGeometry)
        guard let screen = CharacterPlacement.resolveScreen(
            savedNumber: nil,
            referenceFrame: proposed,
            screens: screens,
            mainScreenNumber: NSScreen.main?.characterGeometry.number
        ) else { return }
        characterPanel.setFrameOrigin(
            CharacterPlacement.clampedOrigin(
                proposed.origin,
                size: proposed.size,
                in: screen.visibleFrame
            )
        )
        saveCharacterPosition(on: screen)
        notifyFrameChanged(on: screen)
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
        persist()
    }

    private func notifyFrameChanged(on knownScreen: CharacterScreenGeometry? = nil) {
        let screens = NSScreen.screens.map(\.characterGeometry)
        let screen = knownScreen ?? CharacterPlacement.resolveScreen(
            savedNumber: nil,
            referenceFrame: characterPanel.frame,
            screens: screens,
            mainScreenNumber: NSScreen.main?.characterGeometry.number
        )
        guard let screen else { return }
        onCharacterFrameChanged?(characterPanel.frame, screen.visibleFrame)
    }
}

extension CharacterController: CharacterInteractionOverlayDelegate {
    func characterInteractionOverlayDidRequestConversation(
        _ overlay: CharacterInteractionOverlay
    ) {
        onOpenConversation?()
    }

    func characterInteractionOverlay(
        _ overlay: CharacterInteractionOverlay,
        didRequestMenuFor event: NSEvent
    ) {
        onRequestMenu?(event, overlay)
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
        webViewHost?.replacePointer(
            normalized.flatMap { CharacterPointer(x: $0.x, y: $0.y) }
        )
    }

    func characterInteractionOverlay(
        _ overlay: CharacterInteractionOverlay,
        didChangeDirectInteraction isActive: Bool
    ) {}
}

extension CharacterController: CharacterWebViewHostDelegate {
    func characterWebViewHost(
        _ host: CharacterWebViewHost,
        didChangeStatus status: CharacterWebViewHostStatus
    ) {
        guard host === webViewHost else { return }
        rendererStatus = status
        if status == .ready {
            characterPanel.installRendererView(host.view)
        } else {
            characterPanel.installRendererView(nativeFallbackView)
        }
    }

    func characterWebViewHost(
        _ host: CharacterWebViewHost,
        didReceive message: CharacterRendererMessage
    ) {
        guard host === webViewHost, case .ready = message else { return }
        adapter.runtimeBecameReady(
            presentation: chat.presentation,
            configuration: snapshotConfiguration(phase: chat.presentation.phase)
        )
    }
}
