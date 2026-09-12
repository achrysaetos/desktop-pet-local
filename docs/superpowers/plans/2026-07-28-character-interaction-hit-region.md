# Character Interaction Hit Region Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let transparent space beside the rendered character pass mouse input to underlying applications while preserving all direct character interaction in a centered one-third-width region.

**Architecture:** Keep the existing full-size `CharacterPanel` as an event-transparent renderer and attach a narrow `CharacterInteractionPanel` above it as a child window. `CharacterCoordinator` retains the renderer frame as the only placement and conversation anchor, while a pure geometry helper derives the interaction frame and preserves pointer normalization against the full renderer.

**Tech Stack:** Swift 6, AppKit `NSPanel`/`NSView`/`NSEvent`, XCTest, Xcode 26

## Global Constraints

- The interaction panel width is exactly `rendererFrame.width / 3`; it uses the renderer's full height and horizontal midpoint.
- The full renderer panel always sets `ignoresMouseEvents = true`.
- Click Through changes only the interaction panel's mouse-event handling.
- Placement persistence, screen resolution, reset, size changes, and conversation/attention anchors continue using the full renderer frame.
- Hover is normalized against the full renderer frame, never the narrow interaction frame.
- Preserve existing left-click, drag, right-click event identity, hover throttling, accessibility activation, renderer fallback, and menu-bar Click Through recovery.
- Add no dependencies, preferences, global event monitors, timers, polling, alpha sampling, synthetic clicks, or avatar/size exceptions.
- Do not change the WebView viewport, renderer camera, character dimensions, or vertical interaction region.
- Follow test-driven development: observe each new test fail for the intended missing behavior before writing production code.
- Stage and commit each completed task separately.

---

## File Structure

- `DesktopPet/Character/CharacterPanel.swift`
  - Keep renderer-window and fallback-view construction.
  - Add the pure interaction-frame geometry and the narrow interaction panel.
  - Share only the common panel appearance configuration; keep renderer and interaction event policies explicit.
- `DesktopPet/Character/CharacterInteraction.swift`
  - Keep click/drag/hover state handling.
  - Change hover delivery from overlay-normalized coordinates to screen coordinates.
- `DesktopPet/Character/CharacterCoordinator.swift`
  - Own and attach both panels.
  - Normalize hover through the full renderer frame.
  - Route Click Through to the interaction panel.
  - Synchronize resize and lifecycle cleanup.
- `DesktopPetTests/CharacterInteractionTests.swift`
  - Cover geometry, screen-coordinate hover delivery, panel responsibilities, child-window attachment, Click Through, fallback, and disposal.
- `README.md`
  - Document the renderer/interaction panel boundary and transparent-side pass-through smoke check.

---

### Task 1: Pure Interaction Geometry

**Files:**
- Modify: `DesktopPet/Character/CharacterPanel.swift:1-3`
- Modify: `DesktopPetTests/CharacterInteractionTests.swift:32-42`

**Interfaces:**
- Consumes: `CharacterScale.windowSize`
- Produces: `CharacterInteractionGeometry.interactionFrame(for rendererFrame: NSRect) -> NSRect`
- Produces: `CharacterInteractionGeometry.widthRatio: CGFloat`

- [ ] **Step 1: Run the focused baseline**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  ENABLE_USER_SCRIPT_SANDBOXING=NO \
  -only-testing:DesktopPetTests/CharacterInteractionTests
```

Expected: `CharacterInteractionTests` executes 13 tests with 0 failures.

- [ ] **Step 2: Write the failing geometry test**

Add this test to `CharacterInteractionTests`:

```swift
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
```

- [ ] **Step 3: Run the new test and verify the RED state**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  ENABLE_USER_SCRIPT_SANDBOXING=NO \
  -only-testing:DesktopPetTests/CharacterInteractionTests/testInteractionFrameUsesCenteredThirdAtEveryCharacterScale
```

Expected: compilation fails because `CharacterInteractionGeometry` does not exist.

- [ ] **Step 4: Add the minimal pure geometry**

Add this type near the top of `CharacterPanel.swift`, before `CharacterPanel`:

```swift
enum CharacterInteractionGeometry {
    static let widthRatio: CGFloat = 1.0 / 3.0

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
```

Do not add minimum widths, clamping, size-specific branches, or validation for impossible production frames.

- [ ] **Step 5: Run the focused geometry and interaction tests**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  ENABLE_USER_SCRIPT_SANDBOXING=NO \
  -only-testing:DesktopPetTests/CharacterInteractionTests
```

Expected: 14 tests pass with 0 failures.

- [ ] **Step 6: Commit the geometry**

```bash
git add \
  DesktopPet/Character/CharacterPanel.swift \
  DesktopPetTests/CharacterInteractionTests.swift
git commit -m "feat: define narrow character interaction geometry"
```

---

### Task 2: Preserve Renderer-Space Hover Semantics

**Files:**
- Modify: `DesktopPet/Character/CharacterPanel.swift:3-17`
- Modify: `DesktopPet/Character/CharacterInteraction.swift:76-180`
- Modify: `DesktopPet/Character/CharacterCoordinator.swift:704-733`
- Modify: `DesktopPetTests/CharacterInteractionTests.swift:119-165`
- Modify: `DesktopPetTests/CharacterInteractionTests.swift:295-336`

**Interfaces:**
- Consumes: `CharacterPointerNormalization.normalized(_:in:)`
- Produces: `CharacterInteractionGeometry.normalizedPointer(_:in:) -> NSPoint?`
- Produces: `CharacterInteractionOverlayDelegate.characterInteractionOverlay(_:didHoverAtScreenPoint:)`
- Preserves: `CharacterPointer` values normalized to the full renderer frame

- [ ] **Step 1: Replace the overlay-normalization expectation with a screen-point expectation**

Rename `testDirectPressAlsoForwardsPointerActivityToRendererBridge` to
`testDirectPressForwardsScreenPointAndPointerActivity` and replace its final
assertions with:

```swift
XCTAssertEqual(delegate.directInteractionChanges, [true])
XCTAssertEqual(delegate.hoverScreenPoints, [NSPoint(x: 25, y: 75)])
```

In `InteractionDelegateSpy`, rename:

```swift
private(set) var hoverPoints: [NSPoint?] = []
```

to:

```swift
private(set) var hoverScreenPoints: [NSPoint?] = []
```

and replace its hover delegate method with the not-yet-existing signature:

```swift
func characterInteractionOverlay(
    _ overlay: CharacterInteractionOverlay,
    didHoverAtScreenPoint point: NSPoint?
) {
    hoverScreenPoints.append(point)
}
```

- [ ] **Step 2: Add a failing full-renderer normalization test**

Add:

```swift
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
```

- [ ] **Step 3: Run the two new expectations and verify the RED state**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  ENABLE_USER_SCRIPT_SANDBOXING=NO \
  -only-testing:DesktopPetTests/CharacterInteractionTests/testDirectPressForwardsScreenPointAndPointerActivity \
  -only-testing:DesktopPetTests/CharacterInteractionTests/testInteractionGeometryNormalizesHoverAgainstFullRendererFrame
```

Expected: compilation fails because the delegate signature and
`normalizedPointer(_:in:)` do not exist.

- [ ] **Step 4: Add renderer-frame pointer normalization**

Extend `CharacterInteractionGeometry`:

```swift
static func normalizedPointer(
    _ screenPoint: NSPoint?,
    in rendererFrame: NSRect
) -> NSPoint? {
    screenPoint.flatMap {
        CharacterPointerNormalization.normalized($0, in: rendererFrame)
    }
}
```

- [ ] **Step 5: Make the overlay delegate contract explicitly screen-based**

In `CharacterInteractionOverlayDelegate`, replace:

```swift
func characterInteractionOverlay(
    _ overlay: CharacterInteractionOverlay,
    didHoverAt point: NSPoint?
)
```

with:

```swift
func characterInteractionOverlay(
    _ overlay: CharacterInteractionOverlay,
    didHoverAtScreenPoint point: NSPoint?
)
```

Update `CharacterInteractionOverlay`:

```swift
override func mouseDown(with event: NSEvent) {
    let point = screenPoint(for: event)
    interaction.begin(at: point)
    delegate?.characterInteractionOverlay(self, didHoverAtScreenPoint: point)
    delegate?.characterInteractionOverlay(self, didChangeDirectInteraction: true)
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
```

Delete `normalizedPoint(for:)`; keep `screenPoint(for:)` because drag and hover
now share the same coordinate source.

- [ ] **Step 6: Normalize in the coordinator against the renderer panel**

Replace the coordinator hover delegate method with:

```swift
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
        normalized.map { CharacterPointer(x: $0.x, y: $0.y) }
    )
}
```

This must continue to reference `characterPanel.frame`; do not normalize against
`overlay.bounds` or the future `CharacterInteractionPanel.frame`.

- [ ] **Step 7: Run the complete interaction test class**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  ENABLE_USER_SCRIPT_SANDBOXING=NO \
  -only-testing:DesktopPetTests/CharacterInteractionTests
```

Expected: 15 tests pass with 0 failures. Existing drag, right-click,
accessibility, render-policy, and lifecycle tests remain green.

- [ ] **Step 8: Commit the coordinate-boundary change**

```bash
git add \
  DesktopPet/Character/CharacterPanel.swift \
  DesktopPet/Character/CharacterInteraction.swift \
  DesktopPet/Character/CharacterCoordinator.swift \
  DesktopPetTests/CharacterInteractionTests.swift
git commit -m "refactor: preserve renderer-space character hover"
```

---

### Task 3: Split Rendering and Direct Interaction Into Two Panels

**Files:**
- Modify: `DesktopPet/Character/CharacterPanel.swift:3-71`
- Modify: `DesktopPet/Character/CharacterCoordinator.swift:101-220`
- Modify: `DesktopPet/Character/CharacterCoordinator.swift:513-700`
- Modify: `DesktopPetTests/CharacterInteractionTests.swift:42-81`
- Modify: `DesktopPetTests/CharacterInteractionTests.swift:293-336`

**Interfaces:**
- Consumes: `CharacterInteractionGeometry.interactionFrame(for:)`
- Produces: `CharacterInteractionPanel.init(rendererFrame:clickThrough:)`
- Produces: `CharacterInteractionPanel.align(to:)`
- Produces: `CharacterInteractionPanel.setClickThrough(_:)`
- Produces: `CharacterInteractionPanel.interactionOverlay`
- Preserves: `CharacterPanel.frame` as the sole authoritative placement frame

- [ ] **Step 1: Rewrite the renderer-panel test for event transparency**

Replace `testCharacterPanelIsTransparentNonactivatingAndAllSpaces` with:

```swift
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
```

Update `testCharacterPanelCanSwapToAMeaningfulVisibleFallback`:

```swift
panel.installRendererView(fallback)

XCTAssertNil(renderer.superview)
XCTAssertTrue(panel.rendererView === fallback)
XCTAssertTrue(panel.contentView?.subviews.last === fallback)
XCTAssertEqual(fallback.accessibilityLabel(), "Desktop Pet character unavailable")
```

Keep the existing label/image assertions and add `defer { panel.close() }`.

- [ ] **Step 2: Add failing interaction-panel responsibility tests**

Add:

```swift
func testInteractionPanelOwnsCenteredOverlayAndClickThroughPolicy() {
    let rendererFrame = NSRect(x: 100, y: 200, width: 220, height: 352)
    let panel = CharacterInteractionPanel(
        rendererFrame: rendererFrame,
        clickThrough: false
    )
    defer { panel.close() }

    XCTAssertEqual(
        panel.frame,
        CharacterInteractionGeometry.interactionFrame(for: rendererFrame)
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
        CharacterInteractionGeometry.interactionFrame(for: resizedFrame)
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
```

- [ ] **Step 3: Add a failing coordinator attachment and disposal test**

Add:

```swift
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
        CharacterInteractionGeometry.interactionFrame(for: renderer.frame)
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
```

Add these test stores at file scope:

```swift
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
```

The service factory is never invoked because the test does not connect the
session.

- [ ] **Step 4: Run the new panel tests and verify the RED state**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  ENABLE_USER_SCRIPT_SANDBOXING=NO \
  -only-testing:DesktopPetTests/CharacterInteractionTests/testCharacterPanelIsRendererOnlyTransparentAndEventIgnoring \
  -only-testing:DesktopPetTests/CharacterInteractionTests/testInteractionPanelOwnsCenteredOverlayAndClickThroughPolicy \
  -only-testing:DesktopPetTests/CharacterInteractionTests/testInteractionPanelRealignsAfterRendererResize \
  -only-testing:DesktopPetTests/CharacterInteractionTests/testInteractionChildFollowsRendererMovement \
  -only-testing:DesktopPetTests/CharacterInteractionTests/testCoordinatorAttachesNarrowInteractionChildAndDisposesBothPanels
```

Expected: compilation fails because `CharacterPanel` still exposes a full-size
overlay and `CharacterInteractionPanel` does not exist.

- [ ] **Step 5: Extract the shared visual panel configuration**

Add a file-private helper in `CharacterPanel.swift`:

```swift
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
```

Call it from both panel initializers. Keep `acceptsMouseMovedEvents = true` only
on `CharacterInteractionPanel`.

- [ ] **Step 6: Make `CharacterPanel` renderer-only**

Remove `interactionOverlay` and its constraints from `CharacterPanel`.
Immediately after applying `CharacterPanelAppearance`, set:

```swift
ignoresMouseEvents = true
```

The container should add only `rendererView`:

```swift
rendererView.translatesAutoresizingMaskIntoConstraints = false
container.addSubview(rendererView)
rendererConstraints = [
    rendererView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
    rendererView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
    rendererView.topAnchor.constraint(equalTo: container.topAnchor),
    rendererView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
]
NSLayoutConstraint.activate(rendererConstraints)
```

In `installRendererView(_:)`, replace the positioned insertion with:

```swift
container.addSubview(replacement)
```

The replacement remains constrained to all four container edges.

- [ ] **Step 7: Add the narrow interaction panel**

Add this class to `CharacterPanel.swift`:

```swift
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
```

Do not add a second persisted position or copy the renderer view into this
panel.

- [ ] **Step 8: Wire both panels into `CharacterCoordinator`**

Add:

```swift
private var interactionPanel: CharacterInteractionPanel!
```

Replace the current overlay setup in `configureShell()` with:

```swift
characterPanel = CharacterPanel(frame: frame, rendererView: nativeFallbackView)
interactionPanel = CharacterInteractionPanel(
    rendererFrame: frame,
    clickThrough: preferences.clickThrough
)
interactionPanel.interactionOverlay.delegate = self
characterPanel.addChildWindow(interactionPanel, ordered: .above)
```

Keep the existing `characterPanel.orderFrontRegardless()` call. Do not order the
child independently after attachment.

After `characterPanel.setFrame` in `repositionCharacter()`, add:

```swift
interactionPanel.align(to: characterPanel.frame)
```

Change `setClickThrough(_:)` to:

```swift
private func setClickThrough(_ enabled: Bool) {
    guard preferences.clickThrough != enabled else { return }
    preferences.clickThrough = enabled
    interactionPanel.setClickThrough(enabled)
    persistPreferences()
}
```

Drag and reset continue to move only `characterPanel`; AppKit's child-window
relationship moves the interaction panel with it. Conversation and attention
placement methods continue to read only `characterPanel.frame`.

- [ ] **Step 9: Make dual-panel disposal explicit and idempotent**

Replace the existing host/overlay/panel cleanup in `dispose()` with:

```swift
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
```

Keep state-adapter and conversation cleanup before this block and status-item
removal after it. Clearing the interaction delegate and closing the child
before disposing the renderer host matches the approved lifecycle. Do not rely
on a child window or `NSApp.windows` to retain either panel.

- [ ] **Step 10: Run the interaction and affected menu tests**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  ENABLE_USER_SCRIPT_SANDBOXING=NO \
  -only-testing:DesktopPetTests/CharacterInteractionTests \
  -only-testing:DesktopPetTests/DesktopPetMenuControllerTests
```

Expected: all interaction and menu tests pass. The renderer-panel tests prove
the full window is event-transparent; the coordinator test proves the narrow
child is attached and cleaned up.

- [ ] **Step 11: Run placement, fallback, and conversation regression tests**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  ENABLE_USER_SCRIPT_SANDBOXING=NO \
  -only-testing:DesktopPetTests/CharacterPreferencesTests \
  -only-testing:DesktopPetTests/CharacterWebViewHostTests \
  -only-testing:DesktopPetTests/ConversationPlacementTests \
  -only-testing:DesktopPetTests/ConversationPanelTests
```

Expected: all affected regression tests pass with no placement, fallback, or
conversation-anchor changes.

- [ ] **Step 12: Commit the two-panel interaction boundary**

```bash
git add \
  DesktopPet/Character/CharacterPanel.swift \
  DesktopPet/Character/CharacterCoordinator.swift \
  DesktopPetTests/CharacterInteractionTests.swift
git commit -m "fix: narrow character interaction hit region"
```

---

### Task 4: Documentation and End-to-End Verification

**Files:**
- Modify: `README.md:96-105`
- Modify: `README.md:142-150`

**Interfaces:**
- Consumes: the completed two-panel interaction boundary
- Produces: documented architecture and reproducible manual acceptance steps

- [ ] **Step 1: Update the architecture description**

Replace the `CharacterCoordinator` architecture bullet with:

```markdown
- `CharacterCoordinator` owns character placement, menu commands, semantic state adaptation, and renderer recovery; it coordinates a full-size event-transparent renderer panel with a centered one-third-width interaction child.
```

- [ ] **Step 2: Update the smoke test**

Replace smoke-test step 2 with:

```markdown
2. Right-click the centered character region and confirm the same menu appears at the pointer. Left-click and drag there, then click both transparent side regions and confirm those clicks reach the application underneath.
```

Keep the Click Through recovery step immediately after it.

- [ ] **Step 3: Run the complete Xcode suite**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  ENABLE_USER_SCRIPT_SANDBOXING=NO
```

Expected: every test passes with 0 failures. If an unrelated process-lifecycle
test fails, preserve its result bundle, reproduce it separately, and do not
weaken production interaction behavior or add timing workarounds.

- [ ] **Step 4: Run static integrity checks**

Run:

```bash
git diff --check
rg -n \
  "interactionOverlay|ignoresMouseEvents|didHoverAtScreenPoint|normalizedPointer" \
  DesktopPet/Character/CharacterPanel.swift \
  DesktopPet/Character/CharacterCoordinator.swift \
  DesktopPet/Character/CharacterInteraction.swift
```

Expected:

- `git diff --check` prints nothing.
- The `CharacterPanel` class contains no overlay; `interactionOverlay`
  references in `CharacterPanel.swift` belong only to
  `CharacterInteractionPanel`.
- `CharacterPanel` permanently sets renderer `ignoresMouseEvents = true`.
- `CharacterCoordinator` references `interactionPanel.interactionOverlay`,
  `interactionPanel.setClickThrough`, and full-frame `normalizedPointer`.
- `CharacterInteractionOverlay` emits `didHoverAtScreenPoint`.

- [ ] **Step 5: Perform the focused macOS smoke test**

Build and launch:

```bash
xcodebuild build \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  ENABLE_USER_SCRIPT_SANDBOXING=NO
open DerivedData/Build/Products/Debug/DesktopPet.app
```

Verify:

1. Center-band left-click opens conversation.
2. Center-band drag moves the character and anchored surfaces follow.
3. Center-band right-click opens the shared menu at the pointer.
4. Center-band hover/gaze remains proportional rather than three times more
   sensitive.
5. Left and right transparent side regions activate/click the application
   underneath.
6. Click Through makes the center band pass through as well; the status item
   turns it off.
7. Small, medium, and large sizes remain centered at one-third width.
8. Native renderer fallback leaves the same interaction panel operational.

Quit the app cleanly after the smoke test.

- [ ] **Step 6: Commit documentation and verified acceptance**

```bash
git add README.md
git commit -m "docs: document narrow character interaction"
```

---

## Completion Gate

Before reporting completion:

1. Confirm `git status --short` is clean.
2. Confirm the four task commits are present in order.
3. Confirm the full Xcode suite passed on the final commit.
4. Confirm no global event monitor, event reposting, alpha sampling, new
   preference, or renderer viewport change entered the diff.
5. Confirm the manual pass-through smoke result is reported accurately; do not
   claim unexecuted checks.
