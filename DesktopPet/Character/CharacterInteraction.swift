import AppKit

struct CharacterInteractionStateMachine: Sendable {
    static let dragThreshold: CGFloat = 4
    static let hoverInterval: TimeInterval = 1.0 / 30.0

    private var pointerDownLocation: NSPoint?
    private var lastDragLocation: NSPoint?
    private var dragging = false
    private var lastHoverTime: TimeInterval?

    mutating func begin(at point: NSPoint) {
        pointerDownLocation = point
        lastDragLocation = point
        dragging = false
    }

    mutating func drag(to point: NSPoint) -> NSPoint? {
        guard let pointerDownLocation, let lastDragLocation else { return nil }
        if !dragging {
            let distance = hypot(
                point.x - pointerDownLocation.x,
                point.y - pointerDownLocation.y
            )
            guard distance >= Self.dragThreshold else { return nil }
            dragging = true
        }
        let delta = NSPoint(
            x: point.x - lastDragLocation.x,
            y: point.y - lastDragLocation.y
        )
        self.lastDragLocation = point
        return delta
    }

    mutating func end() -> Bool {
        guard pointerDownLocation != nil else { return false }
        let isClick = !dragging
        pointerDownLocation = nil
        lastDragLocation = nil
        dragging = false
        return isClick
    }

    mutating func shouldForwardHover(at time: TimeInterval) -> Bool {
        guard time.isFinite else { return false }
        if let lastHoverTime, time < lastHoverTime + Self.hoverInterval {
            return false
        }
        lastHoverTime = time
        return true
    }

    mutating func resetHoverThrottle() {
        lastHoverTime = nil
    }
}

enum CharacterPointerNormalization {
    static func normalized(_ point: NSPoint, in bounds: NSRect) -> NSPoint? {
        guard
            bounds.width > 0,
            bounds.height > 0,
            point.x.isFinite,
            point.y.isFinite
        else { return nil }
        let x = (point.x - bounds.minX) / bounds.width
        let y = 1 - ((point.y - bounds.minY) / bounds.height)
        return NSPoint(
            x: min(max(x, 0), 1),
            y: min(max(y, 0), 1)
        )
    }
}

@MainActor
protocol CharacterInteractionOverlayDelegate: AnyObject {
    func characterInteractionOverlayDidRequestConversation(
        _ overlay: CharacterInteractionOverlay
    )
    func characterInteractionOverlay(
        _ overlay: CharacterInteractionOverlay,
        didRequestMenuFor event: NSEvent
    )
    func characterInteractionOverlay(
        _ overlay: CharacterInteractionOverlay,
        didDragBy delta: NSPoint
    )
    func characterInteractionOverlay(
        _ overlay: CharacterInteractionOverlay,
        didHoverAtScreenPoint point: NSPoint?
    )
    func characterInteractionOverlay(
        _ overlay: CharacterInteractionOverlay,
        didChangeDirectInteraction isActive: Bool
    )
}

@MainActor
final class CharacterInteractionOverlay: NSView {
    weak var delegate: (any CharacterInteractionOverlayDelegate)?

    private var interaction = CharacterInteractionStateMachine()
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Desktop Pet character")
        setAccessibilityHelp("Chat with Desktop Pet")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var acceptsFirstResponder: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func updateTrackingAreas() {
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let trackingArea = NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(trackingArea)
        self.trackingArea = trackingArea
        super.updateTrackingAreas()
    }

    override func mouseDown(with event: NSEvent) {
        let point = screenPoint(for: event)
        interaction.begin(at: point)
        delegate?.characterInteractionOverlay(self, didHoverAtScreenPoint: point)
        delegate?.characterInteractionOverlay(self, didChangeDirectInteraction: true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let delta = interaction.drag(to: screenPoint(for: event)) else { return }
        delegate?.characterInteractionOverlay(self, didDragBy: delta)
    }

    override func mouseUp(with event: NSEvent) {
        delegate?.characterInteractionOverlay(self, didChangeDirectInteraction: false)
        if interaction.end() {
            delegate?.characterInteractionOverlayDidRequestConversation(self)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        delegate?.characterInteractionOverlay(self, didRequestMenuFor: event)
    }

    override func mouseMoved(with event: NSEvent) {
        let time = ProcessInfo.processInfo.systemUptime
        guard interaction.shouldForwardHover(at: time) else { return }
        delegate?.characterInteractionOverlay(
            self,
            didHoverAtScreenPoint: screenPoint(for: event)
        )
    }

    override func mouseExited(with event: NSEvent) {
        interaction.resetHoverThrottle()
        delegate?.characterInteractionOverlay(self, didHoverAtScreenPoint: nil)
    }

    override func accessibilityPerformPress() -> Bool {
        delegate?.characterInteractionOverlayDidRequestConversation(self)
        return true
    }

    private func screenPoint(for event: NSEvent) -> NSPoint {
        guard let window else { return event.locationInWindow }
        return window.convertPoint(toScreen: event.locationInWindow)
    }

}
