import AppKit
import Combine
import SwiftUI

enum AttentionPanelGeometry {
    static func size(contentHeight: CGFloat, visibleFrame: NSRect) -> NSSize {
        let usable = visibleFrame.insetBy(
            dx: PetSurfaceMetrics.visibleInset,
            dy: PetSurfaceMetrics.visibleInset
        )
        return NSSize(
            width: min(PetSurfaceMetrics.width, max(usable.width, 0)),
            height: min(
                max(contentHeight, PetSurfaceMetrics.minimumHeight),
                min(PetSurfaceMetrics.maximumHeight, max(usable.height, 0))
            )
        )
    }
}

struct AttentionPanelContentMeasurement {
    private(set) var reportedHeight: CGFloat?

    mutating func report(_ height: CGFloat) -> Bool {
        guard height.isFinite, height > 0, reportedHeight != height else { return false }
        reportedHeight = height
        return true
    }

    func heightForPresentation(fittingHeight: CGFloat?) -> CGFloat {
        if let reportedHeight { return reportedHeight }
        guard let fittingHeight, fittingHeight.isFinite, fittingHeight > 0 else {
            return PetSurfaceMetrics.minimumHeight
        }
        return fittingHeight
    }
}

enum AttentionPanelRefitPolicy {
    static func frameToApply(
        contentHeight: CGFloat,
        currentFrame: NSRect,
        characterFrame: NSRect,
        visibleFrame: NSRect
    ) -> NSRect? {
        let size = AttentionPanelGeometry.size(
            contentHeight: contentHeight,
            visibleFrame: visibleFrame
        )
        let targetFrame = CharacterPlacement.conversationPlacement(
            surfaceSize: size,
            characterFrame: characterFrame,
            visibleFrame: visibleFrame
        ).frame
        return targetFrame == currentFrame ? nil : targetFrame
    }
}

@MainActor
final class AttentionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class AttentionPanelController: NSObject {
    private let session: PetSession
    private(set) var panel: AttentionPanel!
    private var contentMeasurement = AttentionPanelContentMeasurement()
    private var anchor: (characterFrame: NSRect, visibleFrame: NSRect)?
    private var hostingController: NSHostingController<AttentionRootView>!
    private var cancellables: Set<AnyCancellable> = []
    private var disposed = false

    init(session: PetSession) {
        self.session = session
        super.init()

        panel = AttentionPanel(
            contentRect: NSRect(
                origin: .zero,
                size: NSSize(
                    width: PetSurfaceMetrics.width,
                    height: PetSurfaceMetrics.minimumHeight
                )
            ),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .utilityWindow

        hostingController = NSHostingController(
            rootView: AttentionRootView(
                session: session,
                onContentHeightChange: { [weak self] height in
                    self?.updateContentHeight(height)
                }
            )
        )
        panel.contentViewController = hostingController

        session.$pendingRequests
            .map { !$0.isEmpty }
            .removeDuplicates()
            .sink { [weak self] hasPendingRequest in
                guard let self, !self.disposed else { return }
                if hasPendingRequest {
                    self.presentWithoutActivation()
                } else {
                    self.panel.orderOut(nil)
                }
            }
            .store(in: &cancellables)
    }

    func focusPendingRequest() {
        guard !disposed, !session.pendingRequests.isEmpty else { return }
        refitAndPosition(contentHeight: contentHeightForPresentation())
        NSApplication.shared.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    func setAnchor(characterFrame: NSRect, visibleFrame: NSRect) {
        anchor = (characterFrame, visibleFrame)
        guard panel.isVisible else { return }
        refitAndPosition(contentHeight: contentHeightForPresentation())
    }

    func dispose() {
        guard !disposed else { return }
        disposed = true
        cancellables.removeAll()
        panel.orderOut(nil)
    }

    var isVisible: Bool { panel.isVisible }

    private func presentWithoutActivation() {
        refitAndPosition(contentHeight: contentHeightForPresentation())
        panel.orderFrontRegardless()
    }

    private func updateContentHeight(_ height: CGFloat) {
        guard contentMeasurement.report(height), panel.isVisible else { return }
        refitAndPosition(contentHeight: height)
    }

    private func contentHeightForPresentation() -> CGFloat {
        if contentMeasurement.reportedHeight != nil {
            return contentMeasurement.heightForPresentation(fittingHeight: nil)
        }
        let fitting = hostingController.sizeThatFits(
            in: NSSize(
                width: PetSurfaceMetrics.width,
                height: .greatestFiniteMagnitude
            )
        )
        return contentMeasurement.heightForPresentation(fittingHeight: fitting.height)
    }

    private func refitAndPosition(contentHeight: CGFloat) {
        let fallbackVisibleFrame = NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 324, height: 444)
        let visibleFrame = anchor?.visibleFrame ?? fallbackVisibleFrame
        let size = AttentionPanelGeometry.size(
            contentHeight: contentHeight,
            visibleFrame: visibleFrame
        )
        guard let anchor else {
            guard panel.contentLayoutRect.size != size else { return }
            panel.setContentSize(size)
            return
        }
        guard let frame = AttentionPanelRefitPolicy.frameToApply(
            contentHeight: contentHeight,
            currentFrame: panel.frame,
            characterFrame: anchor.characterFrame,
            visibleFrame: anchor.visibleFrame
        ) else { return }
        panel.setFrame(frame, display: panel.isVisible)
    }
}
