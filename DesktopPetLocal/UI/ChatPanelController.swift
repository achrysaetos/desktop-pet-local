import AppKit
import Combine
import SwiftUI

@MainActor
final class ChatPanel: NSPanel {
    static let surfaceWidth: CGFloat = 340
    static let minimumHeight: CGFloat = 120
    static let maximumHeight: CGFloat = 300
    static let defaultSize = NSSize(width: surfaceWidth, height: minimumHeight)

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        animationBehavior = .none
        hidesOnDeactivate = false
    }

    override func cancelOperation(_ sender: Any?) {
        orderOut(nil)
    }
}

@MainActor
final class ChatPanelController: NSObject {
    private let session: ChatSession
    private let panel: ChatPanel
    private let onOpenModelManager: () -> Void
    private var hostingController: NSHostingController<ChatView>!
    private var anchorCharacterFrame: NSRect?
    private var anchorVisibleFrame: NSRect?
    private var currentSide: CharacterConversationSide = .above
    private var refitScheduled = false
    private var cancellables: Set<AnyCancellable> = []
    private var disposed = false

    var isVisible: Bool { panel.isVisible }


    init(
        session: ChatSession,
        onOpenModelManager: @escaping () -> Void
    ) {
        self.session = session
        self.onOpenModelManager = onOpenModelManager
        panel = ChatPanel(contentRect: NSRect(origin: .zero, size: ChatPanel.defaultSize))
        super.init()

        hostingController = NSHostingController(rootView: makeRootView(side: currentSide))
        panel.contentViewController = hostingController
        panel.delegate = self

        session.$presentation
            .sink { [weak self] _ in
                self?.scheduleRefit()
            }
            .store(in: &cancellables)
        session.$conversation
            .sink { [weak self] _ in
                self?.scheduleRefit()
            }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification, object: panel)
            .sink { [weak self] _ in
                self?.handleFocusLoss()
            }
            .store(in: &cancellables)
    }

    func activateFromCharacter() {
        guard !disposed else { return }
        session.clearError()
        NSApplication.shared.activate(ignoringOtherApps: true)
        refitAndPosition()
        panel.makeKeyAndOrderFront(nil)
    }

    func setAnchor(characterFrame: NSRect, visibleFrame: NSRect) {
        anchorCharacterFrame = characterFrame
        anchorVisibleFrame = visibleFrame
        if panel.isVisible { refitAndPosition() }
    }

    func collapse() {
        panel.orderOut(nil)
    }

    func dispose() {
        guard !disposed else { return }
        disposed = true
        cancellables.removeAll()
        panel.delegate = nil
        panel.contentViewController = nil
        panel.close()
        hostingController = nil
    }

    private func scheduleRefit() {
        guard !disposed, !refitScheduled else { return }
        refitScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refitScheduled = false
            self.refitAndPosition()
        }
    }

    private func handleFocusLoss() {        if session.keepsLatestReplyVisible {
            return
        }
        collapse()
    }

    private func refitAndPosition() {
        guard !disposed else { return }
        hostingController.view.layoutSubtreeIfNeeded()
        let fitting = hostingController.view.fittingSize
        let height = min(max(fitting.height, ChatPanel.minimumHeight), ChatPanel.maximumHeight)
        let size = NSSize(width: ChatPanel.surfaceWidth, height: height)

        guard let characterFrame = anchorCharacterFrame ?? fallbackCharacterFrame(),
              let visibleFrame = anchorVisibleFrame ?? NSScreen.main?.visibleFrame
        else { return }
        let placement = CharacterPlacement.conversationPlacement(
            surfaceSize: size,
            characterFrame: characterFrame,
            visibleFrame: visibleFrame
        )
        if placement.side != currentSide {
            currentSide = placement.side
            hostingController.rootView = makeRootView(side: placement.side)
        }
        panel.setContentSize(size)
        panel.setFrame(placement.frame, display: false)
    }

    private func makeRootView(side: CharacterConversationSide) -> ChatView {
        ChatView(
            session: session,
            side: side,
            onDismiss: { [weak self] in self?.collapse() },
            onOpenModelManager: onOpenModelManager
        )
    }

    private func fallbackCharacterFrame() -> NSRect? {
        guard let visibleFrame = NSScreen.main?.visibleFrame else { return nil }
        return NSRect(
            origin: NSPoint(x: visibleFrame.midX, y: visibleFrame.midY),
            size: CharacterScale.medium.windowSize
        )
    }
}

extension ChatPanelController: NSWindowDelegate {}
