# Mirrored Conversation Layout Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make the below-character conversation surface an exact vertical reflection of the above-character surface, with the textbox nearest the character and replies extending away from it.

**Architecture:** Keep `CharacterPlacement.conversationPlacement` as the single placement authority for conversation and attention panels, but make its below candidate and room comparison symmetric with the existing above overlap. Add a small pure section-order policy beside `ConversationSurfaceView`, then let the view render the same reply, interaction, and tail sections in side-dependent order without duplicating their implementations.

**Tech Stack:** Swift 6, AppKit geometry and panels, SwiftUI, XCTest, Xcode `xcodebuild`

## Global Constraints

- Preserve the existing 18% character overlap and remove only the obsolete below-only 10-point gap.
- Prefer above when both complete candidates fit; when neither fits, choose the side with more room and prefer above on a tie.
- Keep one shared placement calculation for conversation and attention panels; do not fork their anchor geometry.
- Reorder only the conversation surface internals; attention form ordering remains unchanged.
- Preserve horizontal centering, screen clamping, surface sizing, scrolling, focus, submission, waiting, collapse, persistence, animation, accessibility, and character behavior.
- Add no preference, persisted state, observer, timer, dependency, or panel.
- Use test-first red/green cycles and commit each independently satisfactory implementation chunk.

---

### Task 1: Mirror the Shared Anchored-Surface Geometry

**Files:**
- Modify: `DesktopPet/Character/CharacterPlacement.swift:19-24,134-184`
- Test: `DesktopPetTests/ConversationPlacementTests.swift:1-51`

**Interfaces:**
- Consumes: `CharacterPlacement.conversationPlacement(surfaceSize:characterFrame:visibleFrame:) -> CharacterConversationPlacement`
- Produces: The same public-in-module function and return type, with a mirrored below candidate; no caller changes

- [ ] **Step 1: Write the failing mirrored-placement tests**

Replace the current mixed above/below test and small-screen expectation with:

```swift
func testPrefersCenteredPlacementAboveThenUsesMirroredBelowCandidate() {
    let visible = NSRect(x: 0, y: 0, width: 1_200, height: 900)
    let surface = NSSize(width: 300, height: 100)

    let above = CharacterPlacement.conversationPlacement(
        surfaceSize: surface,
        characterFrame: NSRect(x: 500, y: 300, width: 220, height: 352),
        visibleFrame: visible
    )
    XCTAssertEqual(above.side, .above)
    XCTAssertEqual(above.frame.origin.x, 460, accuracy: 0.001)
    XCTAssertEqual(above.frame.origin.y, 588.64, accuracy: 0.001)
    XCTAssertEqual(above.frame.size, surface)

    let below = CharacterPlacement.conversationPlacement(
        surfaceSize: surface,
        characterFrame: NSRect(x: 500, y: 650, width: 220, height: 240),
        visibleFrame: visible
    )
    XCTAssertEqual(below.side, .below)
    XCTAssertEqual(below.frame, NSRect(x: 460, y: 593.2, width: 300, height: 100))
}

func testAboveAndBelowCandidatesUseEqualCharacterOverlap() {
    let visible = NSRect(x: 0, y: 0, width: 1_200, height: 900)
    let surface = NSSize(width: 300, height: 100)
    let lowerCharacter = NSRect(x: 500, y: 20, width: 220, height: 200)
    let upperCharacter = NSRect(x: 500, y: 680, width: 220, height: 200)
    let expectedOverlap = lowerCharacter.height
        * CharacterPlacement.conversationOverlapRatio

    let above = CharacterPlacement.conversationPlacement(
        surfaceSize: surface,
        characterFrame: lowerCharacter,
        visibleFrame: visible
    )
    let below = CharacterPlacement.conversationPlacement(
        surfaceSize: surface,
        characterFrame: upperCharacter,
        visibleFrame: visible
    )

    XCTAssertEqual(above.side, .above)
    XCTAssertEqual(below.side, .below)
    XCTAssertEqual(
        lowerCharacter.maxY - above.frame.minY,
        expectedOverlap,
        accuracy: 0.001
    )
    XCTAssertEqual(
        below.frame.maxY - upperCharacter.minY,
        expectedOverlap,
        accuracy: 0.001
    )
    XCTAssertEqual(above.frame.minY + below.frame.maxY, 900, accuracy: 0.001)
}

func testClampsSurfaceSizeAndChoosesMirroredRoomOnAnUnusuallySmallScreen() {
    let placement = CharacterPlacement.conversationPlacement(
        surfaceSize: NSSize(width: 300, height: 200),
        characterFrame: NSRect(x: 100, y: 70, width: 50, height: 50),
        visibleFrame: NSRect(x: 0, y: 0, width: 250, height: 180)
    )

    XCTAssertEqual(placement.side, .below)
    XCTAssertEqual(placement.frame, NSRect(x: 12, y: 12, width: 226, height: 156))
}
```

Keep `testResetPositionPlacesConversationAboveWithEighteenPercentOverlap`
unchanged.

- [ ] **Step 2: Run the focused test target and verify RED**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  ENABLE_USER_SCRIPT_SANDBOXING=NO \
  -only-testing:DesktopPetTests/ConversationPlacementTests
```

Expected: FAIL because the old below candidate uses a 10-point gap, produces
`y = 540`, does not match the 18% overlap, and chooses `.above` in the
small-screen room comparison.

- [ ] **Step 3: Implement the minimal symmetric geometry**

In `CharacterPlacement.swift`, remove:

```swift
static let conversationGap: CGFloat = 10
```

Replace the below candidate:

```swift
let belowOrigin = NSPoint(
    x: clampedX,
    y: characterFrame.minY + overlap - size.height
)
```

Replace the below-room calculation:

```swift
let roomBelow = characterFrame.minY - usableFrame.minY + overlap
```

Do not change horizontal placement, candidate-fit precedence, tie handling, or
final clamping.

- [ ] **Step 4: Run focused placement tests and verify GREEN**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  ENABLE_USER_SCRIPT_SANDBOXING=NO \
  -only-testing:DesktopPetTests/ConversationPlacementTests
```

Expected: `ConversationPlacementTests` passes with zero failures.

- [ ] **Step 5: Run the directly affected placement consumers**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  ENABLE_USER_SCRIPT_SANDBOXING=NO \
  -only-testing:DesktopPetTests/ConversationPlacementTests \
  -only-testing:DesktopPetTests/AttentionPanelTests \
  -only-testing:DesktopPetTests/CharacterPreferencesTests
```

Expected: all selected tests pass with zero failures.

- [ ] **Step 6: Review and commit the geometry chunk**

Run:

```bash
git diff --check
git diff -- DesktopPet/Character/CharacterPlacement.swift DesktopPetTests/ConversationPlacementTests.swift
```

Confirm the diff contains only the mirrored below formula, symmetric room
comparison, obsolete constant removal, and focused test expectations.

Commit:

```bash
git add DesktopPet/Character/CharacterPlacement.swift DesktopPetTests/ConversationPlacementTests.swift
git commit -m "fix: mirror anchored surface placement"
```

---

### Task 2: Mirror Conversation Sections Around the Textbox

**Files:**
- Modify: `DesktopPet/Conversation/ConversationSurfaceView.swift:9-78`
- Test: `DesktopPetTests/ConversationPanelTests.swift:1-13`
- Modify: `README.md:67`

**Interfaces:**
- Consumes: `CharacterConversationSide.above` and `.below`
- Produces: `ConversationSurfaceSection: Hashable` and `ConversationSurfaceLayout.sections(for:hasBubbleContent:) -> [ConversationSurfaceSection]`

- [ ] **Step 1: Write the failing section-order tests**

Add these tests to `ConversationPanelTests`:

```swift
func testConversationSurfaceSectionsAreVerticalMirrors() {
    XCTAssertEqual(
        ConversationSurfaceLayout.sections(for: .above, hasBubbleContent: true),
        [.replies, .interaction, .tail]
    )
    XCTAssertEqual(
        ConversationSurfaceLayout.sections(for: .below, hasBubbleContent: true),
        [.tail, .interaction, .replies]
    )
}

func testConversationSurfaceSectionsOmitOnlyTheTailWithoutBubbleContent() {
    XCTAssertEqual(
        ConversationSurfaceLayout.sections(for: .above, hasBubbleContent: false),
        [.replies, .interaction]
    )
    XCTAssertEqual(
        ConversationSurfaceLayout.sections(for: .below, hasBubbleContent: false),
        [.interaction, .replies]
    )
}
```

- [ ] **Step 2: Run the focused test target and verify RED**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  ENABLE_USER_SCRIPT_SANDBOXING=NO \
  -only-testing:DesktopPetTests/ConversationPanelTests
```

Expected: build/test failure because `ConversationSurfaceLayout` and
`ConversationSurfaceSection` do not yet exist.

- [ ] **Step 3: Add the pure section-order policy**

Immediately after `ConversationSurfaceMetrics` in
`ConversationSurfaceView.swift`, add:

```swift
enum ConversationSurfaceSection: Hashable {
    case replies
    case interaction
    case tail
}

enum ConversationSurfaceLayout {
    static func sections(
        for side: CharacterConversationSide,
        hasBubbleContent: Bool
    ) -> [ConversationSurfaceSection] {
        switch side {
        case .above:
            [.replies, .interaction] + (hasBubbleContent ? [.tail] : [])
        case .below:
            (hasBubbleContent ? [.tail] : []) + [.interaction, .replies]
        }
    }
}
```

- [ ] **Step 4: Render the same sections in policy order**

Replace the direct children of the existing `VStack(spacing: 7)` with:

```swift
ForEach(
    ConversationSurfaceLayout.sections(
        for: panelState.side,
        hasBubbleContent: hasBubbleContent
    ),
    id: \.self
) { section in
    surfaceSection(section)
}
```

Add the following helper inside `ConversationSurfaceView`:

```swift
@ViewBuilder
private func surfaceSection(_ section: ConversationSurfaceSection) -> some View {
    switch section {
    case .replies:
        ForEach(model.messages) { message in
            thought(message)
        }

        if model.state != .waiting, let liveStatus = model.liveStatus {
            thought(liveStatus)
        }

    case .interaction:
        if model.state == .composing {
            composer
        } else if model.state == .waiting {
            waiting
        }

    case .tail:
        thoughtTail
    }
}
```

Remove the old side-specific tail conditionals and old fixed reply/interaction
ordering from the `VStack`. Keep all existing modifiers, measurements,
animations, and section implementations unchanged.

- [ ] **Step 5: Run focused conversation tests and verify GREEN**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  ENABLE_USER_SCRIPT_SANDBOXING=NO \
  -only-testing:DesktopPetTests/ConversationPanelTests \
  -only-testing:DesktopPetTests/ConversationSurfaceModelTests
```

Expected: all selected tests pass with zero failures.

- [ ] **Step 6: Document the mirrored user-visible behavior**

Append this sentence to the conversation/character menu paragraph in
`README.md`:

```markdown
The conversation surface mirrors vertically around the character: its textbox stays nearest the character while replies extend upward above it or downward below it.
```

- [ ] **Step 7: Review and commit the conversation-layout chunk**

Run:

```bash
git diff --check
git diff -- DesktopPet/Conversation/ConversationSurfaceView.swift DesktopPetTests/ConversationPanelTests.swift README.md
```

Confirm there is one pure ordering policy, one rendering path for each section,
no duplicated composer or reply implementation, and no unrelated UI changes.

Commit:

```bash
git add DesktopPet/Conversation/ConversationSurfaceView.swift DesktopPetTests/ConversationPanelTests.swift README.md
git commit -m "fix: mirror conversation content flow"
```

---

### Task 3: Verify the Integrated Mirrored Layout

**Files:**
- Verify only: all files changed by Tasks 1 and 2

**Interfaces:**
- Consumes: Mirrored shared placement from Task 1 and mirrored conversation section order from Task 2
- Produces: A fully verified branch with no additional production interface

- [ ] **Step 1: Run all directly related test suites**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  ENABLE_USER_SCRIPT_SANDBOXING=NO \
  -only-testing:DesktopPetTests/ConversationPlacementTests \
  -only-testing:DesktopPetTests/ConversationPanelTests \
  -only-testing:DesktopPetTests/ConversationSurfaceModelTests \
  -only-testing:DesktopPetTests/AttentionPanelTests \
  -only-testing:DesktopPetTests/CharacterPreferencesTests
```

Expected: all selected tests pass with zero failures.

- [ ] **Step 2: Run the complete test suite**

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

Expected: the complete suite passes with zero failures.

- [ ] **Step 3: Perform focused manual acceptance**

Launch the app from Xcode or the built product and verify:

1. Put the character low enough that the conversation appears above it.
2. Open the conversation and confirm the tail and textbox are nearest the
   character, with retained or streaming replies above the textbox.
3. Put the character high enough that the conversation appears below it.
4. Confirm the below layout is the vertical reflection: tail, textbox, then
   retained or streaming replies extending downward.
5. Compare both states and confirm equal character overlap.
6. Confirm a long reply remains scrollable in both states.
7. Move and resize the character while the surface is visible and confirm it
   remains correctly anchored.
8. Trigger an attention form above and below the character and confirm its
   character-facing distance is symmetric while its internal form order is
   unchanged.

- [ ] **Step 4: Inspect final repository state**

Run:

```bash
git diff --check
git status --short
git log -3 --oneline
```

Expected: no unstaged or uncommitted source changes, with separate design,
geometry, and conversation-flow commits visible at the branch tip.
