import AppKit
import XCTest
@testable import DesktopPet

@MainActor
final class CharacterInteractionTests: XCTestCase {
    func testInteractionFrameUsesCenteredThirdAtEveryCharacterScale() {
        for scale in [CharacterScale.small, .medium, .large] {
            let size = scale.windowSize
            let rendererFrame = NSRect(
                x: 120,
                y: 80,
                width: size.width,
                height: size.height
            )

            let interactionFrame = CharacterInteractionGeometry.interactionFrame(
                for: rendererFrame
            )

            XCTAssertEqual(
                interactionFrame.width,
                rendererFrame.width / 3,
                accuracy: 0.0001
            )
            XCTAssertEqual(interactionFrame.height, rendererFrame.height, accuracy: 0.0001)
            XCTAssertEqual(interactionFrame.midX, rendererFrame.midX, accuracy: 0.0001)
            XCTAssertEqual(interactionFrame.minY, rendererFrame.minY, accuracy: 0.0001)
        }
    }

    func testDragBeginsAtExactlyFourPointsAndSuppressesClick() {
        var interaction = CharacterInteractionStateMachine()
        interaction.begin(at: NSPoint(x: 20, y: 30))

        XCTAssertNil(interaction.drag(to: NSPoint(x: 23.99, y: 30)))
        XCTAssertEqual(
            interaction.drag(to: NSPoint(x: 24, y: 30)),
            NSPoint(x: 4, y: 0)
        )
        XCTAssertEqual(
            interaction.drag(to: NSPoint(x: 27, y: 32)),
            NSPoint(x: 3, y: 2)
        )
        XCTAssertFalse(interaction.end())
    }

    func testReleaseBeforeThresholdIsSingleClick() {
        var interaction = CharacterInteractionStateMachine()
        interaction.begin(at: NSPoint(x: 0, y: 0))

        XCTAssertNil(interaction.drag(to: NSPoint(x: 2, y: 2)))
        XCTAssertTrue(interaction.end())
        XCTAssertFalse(interaction.end())
    }

    func testHoverIsForwardedAtNoMoreThanThirtyHertz() {
        var interaction = CharacterInteractionStateMachine()

        XCTAssertTrue(interaction.shouldForwardHover(at: 10))
        XCTAssertFalse(interaction.shouldForwardHover(at: 10.02))
        XCTAssertTrue(interaction.shouldForwardHover(at: 10 + (1.0 / 30.0)))
        interaction.resetHoverThrottle()
        XCTAssertTrue(interaction.shouldForwardHover(at: 10.001))
    }

    func testCharacterPanelIsRendererOnlyTransparentAndEventIgnoring() {
        let renderer = NSView(frame: .zero)
        let panel = CharacterPanel(
            frame: NSRect(origin: .zero, size: CharacterScale.medium.windowSize),
            rendererView: renderer
        )
        defer { panel.close() }

        XCTAssertTrue(panel.styleMask.contains(.borderless))
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertEqual(panel.level, .floating)
        XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        XCTAssertFalse(panel.isOpaque)
        XCTAssertEqual(panel.backgroundColor, .clear)
        XCTAssertFalse(panel.hasShadow)
        XCTAssertFalse(panel.isMovableByWindowBackground)
        XCTAssertEqual(panel.frame.size, CharacterScale.medium.windowSize)
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertTrue(panel.contentView?.subviews.last === renderer)
        XCTAssertFalse(
            panel.contentView?.subviews.contains(where: {
                $0 is CharacterInteractionOverlay
            }) ?? true
        )
    }

    func testCharacterPanelCanSwapToAMeaningfulVisibleFallback() {
        let renderer = NSView(frame: .zero)
        let panel = CharacterPanel(
            frame: NSRect(origin: .zero, size: CharacterScale.medium.windowSize),
            rendererView: renderer
        )
        defer { panel.close() }
        let fallback = CharacterNativeFallbackView(frame: .zero)

        panel.installRendererView(fallback)

        XCTAssertNil(renderer.superview)
        XCTAssertTrue(panel.rendererView === fallback)
        XCTAssertTrue(panel.contentView?.subviews.last === fallback)
        XCTAssertEqual(fallback.accessibilityLabel(), "Desktop Pet character unavailable")
        let labels = fallback.subviews.compactMap { ($0 as? NSTextField)?.stringValue }
        XCTAssertTrue(labels.contains("Desktop Pet"))
        XCTAssertTrue(labels.contains("Character unavailable"))
        XCTAssertTrue(fallback.subviews.contains { $0 is NSImageView })
    }

    func testInteractionPanelOwnsCenteredOverlayAndClickThroughPolicy() {
        let rendererFrame = NSRect(x: 100, y: 200, width: 220, height: 352)
        let panel = CharacterInteractionPanel(
            rendererFrame: rendererFrame,
            clickThrough: false
        )
        defer { panel.close() }

        XCTAssertEqual(
            panel.frame,
            CharacterInteractionGeometry.interactionFrame(for: rendererFrame).integral
        )
        XCTAssertTrue(panel.contentView === panel.interactionOverlay)
        XCTAssertFalse(panel.ignoresMouseEvents)

        panel.setClickThrough(true)

        XCTAssertTrue(panel.ignoresMouseEvents)
    }

    func testInteractionPanelRealignsAfterRendererResize() {
        let initialFrame = NSRect(x: 100, y: 200, width: 220, height: 352)
        let resizedFrame = NSRect(x: 80, y: 120, width: 280, height: 448)
        let panel = CharacterInteractionPanel(
            rendererFrame: initialFrame,
            clickThrough: false
        )
        defer { panel.close() }

        panel.align(to: resizedFrame)

        XCTAssertEqual(
            panel.frame,
            CharacterInteractionGeometry.interactionFrame(for: resizedFrame).integral
        )
    }

    func testInteractionChildFollowsRendererMovement() {
        let renderer = CharacterPanel(
            frame: NSRect(x: 100, y: 200, width: 220, height: 352),
            rendererView: NSView(frame: .zero)
        )
        let interaction = CharacterInteractionPanel(
            rendererFrame: renderer.frame,
            clickThrough: false
        )
        renderer.addChildWindow(interaction, ordered: .above)
        defer {
            renderer.removeChildWindow(interaction)
            interaction.close()
            renderer.close()
        }
        let initialInteractionOrigin = interaction.frame.origin

        renderer.setFrameOrigin(NSPoint(x: 140, y: 170))

        XCTAssertEqual(
            interaction.frame.origin,
            NSPoint(
                x: initialInteractionOrigin.x + 40,
                y: initialInteractionOrigin.y - 30
            )
        )
    }

    func testInteractionOverlayAccessibilityActionStartsChat() {
        let overlay = CharacterInteractionOverlay(frame: .zero)
        let delegate = InteractionDelegateSpy()
        overlay.delegate = delegate

        XCTAssertEqual(overlay.accessibilityRole(), .button)
        XCTAssertEqual(overlay.accessibilityLabel(), "Desktop Pet character")
        XCTAssertEqual(overlay.accessibilityHelp(), "Chat with Desktop Pet")
        XCTAssertTrue(overlay.accessibilityPerformPress())
        XCTAssertEqual(delegate.conversationRequestCount, 1)
    }

    func testRightClickForwardsOriginalEventForContextMenu() throws {
        let overlay = CharacterInteractionOverlay(frame: .zero)
        let delegate = InteractionDelegateSpy()
        overlay.delegate = delegate
        let event = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: .rightMouseDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 1,
                windowNumber: 0,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: 1
            )
        )

        overlay.rightMouseDown(with: event)

        XCTAssertTrue(delegate.menuOverlay === overlay)
        XCTAssertTrue(delegate.menuEvent === event)
    }

    func testDirectPressForwardsScreenPointAndPointerActivity() throws {
        let overlay = CharacterInteractionOverlay(
            frame: NSRect(x: 0, y: 0, width: 100, height: 100)
        )
        let delegate = InteractionDelegateSpy()
        overlay.delegate = delegate
        let press = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: NSPoint(x: 25, y: 75),
                modifierFlags: [],
                timestamp: 1,
                windowNumber: 0,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: 1
            )
        )

        overlay.mouseDown(with: press)

        XCTAssertEqual(delegate.directInteractionChanges, [true])
        XCTAssertEqual(delegate.hoverScreenPoints, [NSPoint(x: 25, y: 75)])
    }

    func testInteractionGeometryNormalizesHoverAgainstFullRendererFrame() {
        let rendererFrame = NSRect(x: 100, y: 200, width: 220, height: 352)

        XCTAssertEqual(
            CharacterInteractionGeometry.normalizedPointer(
                NSPoint(x: 155, y: 464),
                in: rendererFrame
            ),
            NSPoint(x: 0.25, y: 0.25)
        )
        XCTAssertNil(
            CharacterInteractionGeometry.normalizedPointer(nil, in: rendererFrame)
        )
    }

    func testPointerNormalizationUsesRendererTopOriginAndClamps() {
        let bounds = NSRect(x: 10, y: 20, width: 100, height: 200)

        XCTAssertEqual(
            CharacterPointerNormalization.normalized(
                NSPoint(x: 35, y: 170),
                in: bounds
            ),
            NSPoint(x: 0.25, y: 0.25)
        )
        XCTAssertEqual(
            CharacterPointerNormalization.normalized(
                NSPoint(x: -100, y: 500),
                in: bounds
            ),
            NSPoint(x: 0, y: 0)
        )
        XCTAssertNil(
            CharacterPointerNormalization.normalized(.zero, in: .zero)
        )
    }

    func testCoordinatorMapsPreferencesToRendererConfiguration() {
        var preferences = CharacterPreferences(
            avatar: .male,
            scale: .large,
            pausedAnimations: true,
            forceReducedMotion: false
        )
        XCTAssertEqual(
            CharacterCoordinator.snapshotConfiguration(
                preferences: preferences,
                systemReducedMotion: true,
                renderPolicy: .suspended,
                dancing: true
            ),
            CharacterSnapshotConfiguration(
                reducedMotion: true,
                renderPolicy: .suspended,
                avatar: .male,
                scale: .large,
                dancing: true
            )
        )

        preferences.pausedAnimations = false
        preferences.forceReducedMotion = true
        XCTAssertEqual(
            CharacterCoordinator.snapshotConfiguration(
                preferences: preferences,
                systemReducedMotion: false,
                renderPolicy: .idle,
                dancing: false
            ).renderPolicy,
            .idle
        )
        XCTAssertTrue(
            CharacterCoordinator.snapshotConfiguration(
                preferences: preferences,
                systemReducedMotion: false,
                renderPolicy: .idle,
                dancing: false
            ).reducedMotion
        )
    }

    func testRendererSurfaceKeepsFallbackUntilSnapshotAcknowledgedReady() {
        XCTAssertEqual(CharacterRendererSurface(status: .loading), .nativeFallback)
        XCTAssertEqual(CharacterRendererSurface(status: .fallback), .nativeFallback)
        XCTAssertEqual(CharacterRendererSurface(status: .ready), .webView)
    }

    func testRenderPolicyPrecedenceCoversLifecycleWorkAndDirectActivity() {
        var inputs = CharacterRenderPolicyInputs(
            isPaused: false,
            isScreenAsleep: false,
            isCharacterOccluded: false,
            hasActiveTool: false,
            hasAttention: false,
            hasDirectInteraction: false,
            health: .ready
        )
        XCTAssertEqual(inputs.policy, .idle)

        inputs.health = .working
        XCTAssertEqual(inputs.policy, .active)
        inputs.health = .ready
        inputs.hasActiveTool = true
        XCTAssertEqual(inputs.policy, .active)
        inputs.hasActiveTool = false
        inputs.hasAttention = true
        XCTAssertEqual(inputs.policy, .active)
        inputs.hasAttention = false
        inputs.hasDirectInteraction = true
        XCTAssertEqual(inputs.policy, .active)

        inputs.isPaused = true
        XCTAssertEqual(inputs.policy, .suspended)
        inputs.isPaused = false
        inputs.isScreenAsleep = true
        XCTAssertEqual(inputs.policy, .suspended)
        inputs.isScreenAsleep = false
        inputs.isCharacterOccluded = true
        XCTAssertEqual(inputs.policy, .suspended)
    }

    func testRenderLifecycleMapsWorkspaceNotificationsAndDeduplicatesTransitions() throws {
        var lifecycle = CharacterRenderLifecycleState()
        XCTAssertEqual(
            CharacterRenderLifecycleEvent(
                workspaceNotificationName: NSWorkspace.screensDidSleepNotification
            ),
            .screenSleep
        )
        XCTAssertEqual(
            CharacterRenderLifecycleEvent(
                workspaceNotificationName: NSWorkspace.screensDidWakeNotification
            ),
            .screenWake
        )
        XCTAssertNil(
            CharacterRenderLifecycleEvent(
                workspaceNotificationName: NSWorkspace.didLaunchApplicationNotification
            )
        )

        XCTAssertTrue(lifecycle.apply(.screenSleep))
        XCTAssertFalse(lifecycle.apply(.screenSleep))
        XCTAssertTrue(lifecycle.isScreenAsleep)
        XCTAssertTrue(lifecycle.apply(.screenWake))
        XCTAssertFalse(lifecycle.isScreenAsleep)
        XCTAssertTrue(lifecycle.apply(.occlusionChanged(isVisible: false)))
        XCTAssertTrue(lifecycle.isCharacterOccluded)
        XCTAssertFalse(lifecycle.apply(.occlusionChanged(isVisible: false)))
        XCTAssertTrue(lifecycle.apply(.pointerPresenceChanged(true)))
        XCTAssertTrue(lifecycle.hasDirectInteraction)
        XCTAssertTrue(lifecycle.apply(.pointerPresenceChanged(false)))
        XCTAssertFalse(lifecycle.hasDirectInteraction)
        XCTAssertTrue(lifecycle.apply(.pointerPressChanged(true)))
        XCTAssertTrue(lifecycle.hasDirectInteraction)
        XCTAssertTrue(lifecycle.apply(.screenSleep))
        XCTAssertFalse(lifecycle.hasDirectInteraction)
        XCTAssertTrue(lifecycle.apply(.screenWake))
        XCTAssertTrue(lifecycle.apply(.pointerPressChanged(true)))
        XCTAssertTrue(lifecycle.apply(.occlusionChanged(isVisible: false)))
        XCTAssertFalse(lifecycle.hasDirectInteraction)
    }

    func testCoordinatorAttachesNarrowInteractionChildAndDisposesBothPanels() throws {
        let existingWindows = Set(NSApp.windows.map { ObjectIdentifier($0) })
        let session = PetSession(
            serviceFactory: { CodexAppServer.live() },
            preferencesStore: CharacterInteractionPetPreferencesStore()
        )
        let attention = AttentionPanelController(session: session)
        let coordinator = CharacterCoordinator(
            session: session,
            attentionPanelController: attention,
            preferencesStore: CharacterInteractionPreferencesStore(),
            legacyPositionStore: CharacterInteractionLegacyPositionStore(),
            bundle: Bundle(for: CharacterInteractionTests.self)
        )

        let renderer = try XCTUnwrap(
            NSApp.windows.compactMap { $0 as? CharacterPanel }.first {
                !existingWindows.contains(ObjectIdentifier($0))
            }
        )
        let interaction = try XCTUnwrap(
            NSApp.windows.compactMap { $0 as? CharacterInteractionPanel }.first {
                !existingWindows.contains(ObjectIdentifier($0))
            }
        )

        XCTAssertTrue(interaction.parent === renderer)
        XCTAssertEqual(
            interaction.frame,
            CharacterInteractionGeometry.interactionFrame(for: renderer.frame).integral
        )
        XCTAssertTrue(renderer.ignoresMouseEvents)
        XCTAssertFalse(interaction.ignoresMouseEvents)
        XCTAssertNotNil(interaction.interactionOverlay.delegate)

        coordinator.dispose()
        coordinator.dispose()

        XCTAssertNil(interaction.parent)
        XCTAssertNil(interaction.interactionOverlay.delegate)
        XCTAssertFalse(interaction.isVisible)
        XCTAssertFalse(renderer.isVisible)
    }

}

private final class CharacterInteractionPreferencesStore:
    CharacterPreferencesStoring
{
    private var preferences = CharacterPreferences()

    func load() -> CharacterPreferences { preferences }

    func save(_ preferences: CharacterPreferences) -> Bool {
        self.preferences = preferences
        return true
    }
}

private final class CharacterInteractionLegacyPositionStore:
    CharacterLegacyPositionStoring
{
    func loadOrigin() -> NSPoint? { nil }
    func clearOrigin() {}
}

private final class CharacterInteractionPetPreferencesStore:
    PetPreferencesStoring,
    @unchecked Sendable
{
    private var preferences = PetPreferences(selectedFolderPath: "/tmp")

    func load() -> PetPreferences { preferences }

    func save(_ preferences: PetPreferences) {
        self.preferences = preferences
    }
}

@MainActor
private final class InteractionDelegateSpy: CharacterInteractionOverlayDelegate {
    private(set) var conversationRequestCount = 0
    private(set) weak var menuOverlay: CharacterInteractionOverlay?
    private(set) var menuEvent: NSEvent?
    private(set) var hoverScreenPoints: [NSPoint?] = []
    private(set) var directInteractionChanges: [Bool] = []

    func characterInteractionOverlayDidRequestConversation(
        _ overlay: CharacterInteractionOverlay
    ) {
        conversationRequestCount += 1
    }

    func characterInteractionOverlay(
        _ overlay: CharacterInteractionOverlay,
        didRequestMenuFor event: NSEvent
    ) {
        menuOverlay = overlay
        menuEvent = event
    }

    func characterInteractionOverlay(
        _ overlay: CharacterInteractionOverlay,
        didDragBy delta: NSPoint
    ) {}

    func characterInteractionOverlay(
        _ overlay: CharacterInteractionOverlay,
        didHoverAtScreenPoint point: NSPoint?
    ) {
        hoverScreenPoints.append(point)
    }

    func characterInteractionOverlay(
        _ overlay: CharacterInteractionOverlay,
        didChangeDirectInteraction isActive: Bool
    ) {
        directInteractionChanges.append(isActive)
    }

}
