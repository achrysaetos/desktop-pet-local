import AppKit

enum CharacterInteractionGeometry {
    static let widthRatio: CGFloat = 1.0 / 3.0

    static func normalizedPointer(
        _ screenPoint: NSPoint?,
        in rendererFrame: NSRect
    ) -> NSPoint? {
        screenPoint.flatMap {
            CharacterPointerNormalization.normalized($0, in: rendererFrame)
        }
    }

    static func interactionFrame(for rendererFrame: NSRect) -> NSRect {
        let width = rendererFrame.width * widthRatio
        return NSRect(
            x: rendererFrame.midX - width / 2,
            y: rendererFrame.minY,
            width: width,
            height: rendererFrame.height
        )
    }
}

@MainActor
private enum CharacterPanelAppearance {
    static func apply(to panel: NSPanel) {
        panel.level = .floating
        panel.collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .stationary,
        ]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.isMovableByWindowBackground = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
    }
}

@MainActor
final class CharacterPanel: NSPanel, VoiceMediaViewMounting {
    private(set) var rendererView: NSView
    private var rendererConstraints: [NSLayoutConstraint] = []
    private var voiceMediaView: NSView?
    private var voiceMediaConstraints: [NSLayoutConstraint] = []

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(frame: NSRect, rendererView: NSView) {
        self.rendererView = rendererView
        super.init(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        CharacterPanelAppearance.apply(to: self)
        ignoresMouseEvents = true

        let container = NSView(frame: NSRect(origin: .zero, size: frame.size))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.clear.cgColor
        rendererView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(rendererView)
        rendererConstraints = [
            rendererView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            rendererView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            rendererView.topAnchor.constraint(equalTo: container.topAnchor),
            rendererView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ]
        NSLayoutConstraint.activate(rendererConstraints)
        contentView = container
    }

    func installRendererView(_ replacement: NSView) {
        guard replacement !== rendererView, let container = contentView else { return }
        NSLayoutConstraint.deactivate(rendererConstraints)
        rendererView.removeFromSuperview()
        rendererView = replacement
        replacement.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(replacement)
        rendererConstraints = [
            replacement.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            replacement.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            replacement.topAnchor.constraint(equalTo: container.topAnchor),
            replacement.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ]
        NSLayoutConstraint.activate(rendererConstraints)
    }

    func mountVoiceMediaView(_ view: NSView) {
        guard let container = contentView else { return }
        guard voiceMediaView !== view else { return }
        removeVoiceMediaView()

        voiceMediaView = view
        view.translatesAutoresizingMaskIntoConstraints = false
        view.alphaValue = 0
        view.setAccessibilityHidden(true)
        container.addSubview(view, positioned: .below, relativeTo: rendererView)
        voiceMediaConstraints = [
            view.widthAnchor.constraint(equalToConstant: 1),
            view.heightAnchor.constraint(equalToConstant: 1),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ]
        NSLayoutConstraint.activate(voiceMediaConstraints)
    }

    func unmountVoiceMediaView(_ view: NSView) {
        guard voiceMediaView === view else { return }
        removeVoiceMediaView()
    }

    override func close() {
        removeVoiceMediaView()
        super.close()
    }

    private func removeVoiceMediaView() {
        NSLayoutConstraint.deactivate(voiceMediaConstraints)
        voiceMediaConstraints = []
        voiceMediaView?.removeFromSuperview()
        voiceMediaView = nil
    }
}

@MainActor
final class CharacterInteractionPanel: NSPanel {
    let interactionOverlay: CharacterInteractionOverlay

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(rendererFrame: NSRect, clickThrough: Bool) {
        let frame = CharacterInteractionGeometry.interactionFrame(for: rendererFrame)
        interactionOverlay = CharacterInteractionOverlay(
            frame: NSRect(origin: .zero, size: frame.size)
        )
        super.init(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        CharacterPanelAppearance.apply(to: self)
        acceptsMouseMovedEvents = true
        interactionOverlay.autoresizingMask = [.width, .height]
        contentView = interactionOverlay
        setClickThrough(clickThrough)
    }

    func align(to rendererFrame: NSRect) {
        setFrame(
            CharacterInteractionGeometry.interactionFrame(for: rendererFrame),
            display: true
        )
    }

    func setClickThrough(_ enabled: Bool) {
        ignoresMouseEvents = enabled
    }
}

@MainActor
final class CharacterNativeFallbackView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Desktop Pet character unavailable")

        let imageView = NSImageView()
        imageView.image = NSImage(
            systemSymbolName: "pawprint.fill",
            accessibilityDescription: "Desktop Pet"
        )
        imageView.contentTintColor = .secondaryLabelColor
        imageView.imageScaling = .scaleProportionallyUpOrDown

        let title = NSTextField(labelWithString: "Desktop Pet")
        title.font = .systemFont(ofSize: 16, weight: .semibold)
        title.textColor = .labelColor
        title.alignment = .center

        let detail = NSTextField(labelWithString: "Character unavailable")
        detail.font = .systemFont(ofSize: 12, weight: .regular)
        detail.textColor = .secondaryLabelColor
        detail.alignment = .center

        for subview in [imageView, title, detail] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            addSubview(subview)
        }
        NSLayoutConstraint.activate([
            imageView.centerXAnchor.constraint(equalTo: centerXAnchor),
            imageView.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -25),
            imageView.widthAnchor.constraint(equalToConstant: 52),
            imageView.heightAnchor.constraint(equalToConstant: 52),
            title.topAnchor.constraint(equalTo: imageView.bottomAnchor, constant: 10),
            title.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 8),
            title.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            title.centerXAnchor.constraint(equalTo: centerXAnchor),
            detail.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 3),
            detail.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 8),
            detail.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            detail.centerXAnchor.constraint(equalTo: centerXAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }
}
