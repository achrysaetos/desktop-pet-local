# Auto-Sizing Conversation Content Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make the shared text/voice composer grow with wrapped content up to 105 points and make indicator-free text/voice response viewports always follow streamed content to the bottom.

**Architecture:** Keep the existing AppKit-backed composer and SwiftUI reply `ScrollView`. Measure the composer's real `NSLayoutManager` used height at its current viewport width, clamp it to 105 points, and keep its document end visible; add a stable bottom anchor to each shared reply viewport and scroll to it whenever message text changes.

**Tech Stack:** Swift 6, AppKit (`NSTextView`, `NSScrollView`, TextKit), SwiftUI (`NSViewRepresentable`, `ScrollViewReader`), XCTest.

## Global Constraints

- The composer maximum height is exactly 105 points.
- The reply viewport maximum height remains exactly 120 points.
- The panel remains 300 points wide with its existing 420-point maximum height.
- Text input and Live Voice must use the same sizing and auto-follow paths.
- New content always returns composer and reply viewports to the bottom.
- Vertical and horizontal scroll indicators remain disabled.
- Do not change keyboard handling, focus policy, accessibility copy, message projection, persistence, networking, or stream throttling.
- Do not add dependencies, preferences, animated scrolling, or mode-specific duplicate implementations.
- Follow red-green TDD: each production behavior must first be demonstrated by a focused failing test.

---

### Task 1: Measure and Follow Real Composer Content

**Files:**
- Modify: `DesktopPet/Conversation/ConversationComposer.swift:86-286`
- Modify: `DesktopPetTests/ConversationComposerTests.swift:1-209`

**Interfaces:**
- Consumes: the existing `ConversationComposerTextView` bindings, the enclosing `NSScrollView` content width, and the existing TextKit `NSLayoutManager`/`NSTextContainer`.
- Produces: `ConversationComposerHeight.maximumHeight`, `ConversationComposerHeight.resolve(contentHeight:lineHeight:)`, and one coordinator layout path used by editable text and read-only voice transcript updates.

- [ ] **Step 1: Replace the hard-line unit tests with failing rendered-height boundaries**

Name the break before writing the assertions: these tests must fail if the
composer still derives height from newline count or uses the old four-line
cap.

Replace the three `ConversationComposerHeight` tests with:

```swift
func testRenderedContentHeightStartsAtOneLineAndUsesMeasuredHeight() {
    XCTAssertEqual(
        ConversationComposerHeight.resolve(
            contentHeight: 0,
            lineHeight: 18
        ),
        18
    )
    XCTAssertEqual(
        ConversationComposerHeight.resolve(
            contentHeight: 63,
            lineHeight: 18
        ),
        63
    )
}

func testRenderedContentHeightCapsAt105Points() {
    XCTAssertEqual(
        ConversationComposerHeight.resolve(
            contentHeight: 240,
            lineHeight: 18
        ),
        105
    )
}
```

Expected production mutation caught: restoring `hardLineCount(in:)`, clamping
to four line heights, or returning raw content height makes at least one
literal assertion fail.

- [ ] **Step 2: Add failing real-view tests for wrapped text, auto-follow, and hidden indicators**

Add an observable test probe and a real SwiftUI/AppKit host at the bottom of
`ConversationComposerTests.swift`:

```swift
@MainActor
private final class ConversationComposerProbe: ObservableObject {
    @Published var text: String
    @Published var height = ConversationBubbleMetrics.appKitLineHeight

    init(text: String) {
        self.text = text
    }
}

private struct ConversationComposerProbeView: View {
    @ObservedObject var probe: ConversationComposerProbe
    let isEditable: Bool

    var body: some View {
        ConversationComposerTextView(
            text: $probe.text,
            height: $probe.height,
            focusRequest: 0,
            canFocus: false,
            isEditable: isEditable,
            accessibilityLabel: isEditable
                ? "Message Desktop Pet"
                : "Live Voice transcript",
            onSubmit: {},
            onCancel: {}
        )
        .frame(width: 120, height: probe.height)
    }
}

@MainActor
private func layoutComposer(
    _ host: NSHostingView<ConversationComposerProbeView>
) {
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    host.layoutSubtreeIfNeeded()
}

@MainActor
private func composerIsAtDocumentEnd(_ scrollView: NSScrollView) -> Bool {
    guard let documentView = scrollView.documentView else { return false }
    return scrollView.contentView.documentVisibleRect.maxY
        >= documentView.bounds.maxY - 1
}

@MainActor
private func scrollComposerToTop(_ scrollView: NSScrollView) {
    scrollView.contentView.scroll(to: .zero)
    scrollView.reflectScrolledClipView(scrollView.contentView)
}
```

Add two behavior tests:

```swift
@MainActor
func testWrappedEditableTextGrowsTo105AndFollowsEndWithoutIndicators() throws {
    let probe = ConversationComposerProbe(text: "")
    let host = NSHostingView(
        rootView: ConversationComposerProbeView(
            probe: probe,
            isEditable: true
        )
    )
    host.frame = NSRect(x: 0, y: 0, width: 120, height: 105)
    layoutComposer(host)

    let scrollView = try XCTUnwrap(
        firstDescendant(of: NSScrollView.self, in: host)
    )
    let textView = try XCTUnwrap(scrollView.documentView as? NSTextView)

    textView.string = "one two three four five"
    textView.didChangeText()
    layoutComposer(host)
    XCTAssertGreaterThan(
        probe.height,
        ConversationBubbleMetrics.appKitLineHeight
    )
    XCTAssertLessThan(probe.height, 105)

    textView.string = String(repeating: "wrapped editable input ", count: 80)
    textView.didChangeText()
    layoutComposer(host)
    XCTAssertEqual(probe.height, 105, accuracy: 0.5)

    scrollComposerToTop(scrollView)
    textView.string += "Newest typed tail."
    textView.didChangeText()
    layoutComposer(host)

    XCTAssertTrue(composerIsAtDocumentEnd(scrollView))
    XCTAssertEqual(probe.text, textView.string)
    XCTAssertFalse(scrollView.hasVerticalScroller)
    XCTAssertFalse(scrollView.hasHorizontalScroller)
}

@MainActor
func testProgrammaticVoiceTranscriptUsesSameHeightAndEndFollowing() throws {
    let probe = ConversationComposerProbe(text: "Short transcript")
    let host = NSHostingView(
        rootView: ConversationComposerProbeView(
            probe: probe,
            isEditable: false
        )
    )
    host.frame = NSRect(x: 0, y: 0, width: 120, height: 105)
    layoutComposer(host)

    probe.text = String(repeating: "recognized voice transcript ", count: 80)
    layoutComposer(host)

    let scrollView = try XCTUnwrap(
        firstDescendant(of: NSScrollView.self, in: host)
    )
    let textView = try XCTUnwrap(scrollView.documentView as? NSTextView)
    XCTAssertEqual(probe.height, 105, accuracy: 0.5)

    scrollComposerToTop(scrollView)
    probe.text += " Newest recognized tail."
    layoutComposer(host)

    XCTAssertTrue(composerIsAtDocumentEnd(scrollView))
    XCTAssertFalse(textView.isEditable)
    XCTAssertFalse(scrollView.hasVerticalScroller)
    XCTAssertFalse(scrollView.hasHorizontalScroller)
}
```

Expected production mutation caught: ignoring wrapped layout keeps the
moderate editable text at one line; skipping the delegate path fails to copy
typed content and grow it; omitting the programmatic path leaves the voice
test short; omitting the end-range scroll leaves either manually displaced
viewport above the document end.

- [ ] **Step 3: Run the focused tests and verify RED**

Run outside the sandbox because Xcode macro plugins require host services:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/ConversationComposerTests
```

Expected: build/test failure because
`ConversationComposerHeight.resolve(contentHeight:lineHeight:)` does not
exist; after only changing the signature, the real-view tests must still fail
because wrapped content remains one line and the viewport is not forced to the
document end.

- [ ] **Step 4: Implement measured height with the exact 105-point clamp**

Replace the hard-line implementation in `ConversationComposer.swift`:

```swift
enum ConversationComposerHeight {
    static let maximumHeight: CGFloat = 105

    static func resolve(
        contentHeight: CGFloat,
        lineHeight: CGFloat
    ) -> CGFloat {
        min(max(contentHeight, lineHeight), maximumHeight)
    }
}
```

Delete `hardLineCount(in:)`; no caller should derive layout from string
newlines.

- [ ] **Step 5: Configure the document view for measured vertical layout**

In `makeNSView`, keep both scroll indicators false and add the standard
document sizing bounds before assigning `documentView`:

```swift
textView.minSize = NSSize(
    width: 0,
    height: ConversationBubbleMetrics.appKitLineHeight
)
textView.maxSize = NSSize(
    width: CGFloat.greatestFiniteMagnitude,
    height: CGFloat.greatestFiniteMagnitude
)
```

Do not change editability, selection, typography, text-container padding,
focus, or key handling.

- [ ] **Step 6: Replace newline sizing with one shared TextKit layout pass**

Change both `textDidChange` and `updateNSView` to call
`updateLayout(for:in:)`, passing the enclosing scroll view:

```swift
func textDidChange(_ notification: Notification) {
    guard
        let textView = notification.object as? NSTextView,
        let scrollView = textView.enclosingScrollView
    else { return }
    updateLayout(for: textView, in: scrollView)
    guard parent.isEditable else { return }
    if parent.text != textView.string {
        parent.text = textView.string
    }
}

func updateLayout(
    for textView: NSTextView,
    in scrollView: NSScrollView
) {
    guard
        let layoutManager = textView.layoutManager,
        let textContainer = textView.textContainer
    else { return }

    let lineHeight = layoutManager.defaultLineHeight(
        for: textView.font ?? ConversationBubbleMetrics.appKitFont
    )
    let viewportWidth = scrollView.contentSize.width
    guard viewportWidth > 0 else {
        if abs(parent.height - lineHeight) > 0.5 {
            parent.height = lineHeight
        }
        return
    }

    textContainer.containerSize = NSSize(
        width: viewportWidth,
        height: CGFloat.greatestFiniteMagnitude
    )
    layoutManager.ensureLayout(for: textContainer)
    let contentHeight = layoutManager.usedRect(for: textContainer).height
    let resolved = ConversationComposerHeight.resolve(
        contentHeight: contentHeight,
        lineHeight: lineHeight
    )

    textView.setFrameSize(
        NSSize(
            width: viewportWidth,
            height: max(contentHeight, resolved)
        )
    )
    if abs(parent.height - resolved) > 0.5 {
        parent.height = resolved
    }
    textView.scrollRangeToVisible(
        NSRange(location: textView.string.utf16.count, length: 0)
    )
}
```

Update the representable call site:

```swift
context.coordinator.updateLayout(for: textView, in: scrollView)
```

This call remains after any programmatic `textView.string = text`, so voice
transcripts use the exact same measurement and auto-follow path.

- [ ] **Step 7: Run focused tests and verify GREEN**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/ConversationComposerTests
```

Expected: all `ConversationComposerTests` pass. Confirm the two real-view
tests report exactly 105 points, both indicators false, and document-end
visibility true.

- [ ] **Step 8: Review Task 1 mutations and commit**

Check that each realistic regression is caught:

- restore newline counting -> wrapped editable test fails;
- omit the 105 clamp -> both long-content tests fail;
- skip programmatic layout -> voice test fails;
- remove end-range scrolling -> both end-position assertions fail;
- enable a scroller -> indicator assertions fail.

Then run:

```bash
git diff --check
git add \
  DesktopPet/Conversation/ConversationComposer.swift \
  DesktopPetTests/ConversationComposerTests.swift
git commit -m "fix: auto-size conversation composer"
```

---

### Task 2: Follow Text and Voice Replies While Streaming

**Files:**
- Modify: `DesktopPet/Conversation/ConversationSurfaceView.swift:157-191`
- Modify: `DesktopPetTests/ConversationSurfaceModelTests.swift:260-430`
- Verify: `DesktopPetTests/ConversationPanelTests.swift`

**Interfaces:**
- Consumes: `ConversationDisplayMessage.id`, `ConversationDisplayMessage.text`, the existing indicator-free 120-point reply `ScrollView`, and both ordinary/voice `ConversationSurfaceModel` update paths.
- Produces: a stable `ConversationReplyTailID` and one shared immediate scroll-to-tail behavior for every reply message.

- [ ] **Step 1: Add a real scroll-position assertion helper**

At the bottom of `ConversationSurfaceModelTests.swift`, add:

```swift
@MainActor
private func scrollToTop(_ scrollView: NSScrollView) {
    scrollView.contentView.scroll(to: .zero)
    scrollView.reflectScrolledClipView(scrollView.contentView)
}

@MainActor
private func replyIsAtDocumentEnd(_ scrollView: NSScrollView) -> Bool {
    guard let documentView = scrollView.documentView else { return false }
    return scrollView.contentView.documentVisibleRect.maxY
        >= documentView.bounds.maxY - 1
}

@MainActor
private func settleReplyLayout(_ hostingView: NSHostingView<ConversationSurfaceView>) {
    hostingView.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    hostingView.layoutSubtreeIfNeeded()
}
```

These helpers inspect the real native scroll viewport. They do not mock
SwiftUI scrolling or assert implementation callbacks.

- [ ] **Step 2: Write the failing ordinary-text streaming test**

Add next to the existing long-reply tests:

```swift
func testStreamedTextReplyAlwaysReturnsToDocumentEndWithoutIndicators() throws {
    let model = ConversationSurfaceModel()
    model.consume(
        presentation(
            health: .working,
            turnID: "turn",
            responseRevision: 1
        ),
        responseText: {
            String(repeating: "Initial streamed line.\n", count: 80)
        }
    )
    let session = PetSession(
        serviceFactory: { fatalError("The surface test does not connect.") },
        preferencesStore: ConversationSurfaceTestPreferencesStore()
    )
    let hostingView = NSHostingView(
        rootView: ConversationSurfaceView(
            session: session,
            liveVoice: session.liveVoice,
            model: model,
            panelState: ConversationPanelViewState(),
            onSubmit: { _ in },
            onStop: {},
            onCollapse: {},
            onContentSizeChange: {},
            onScrollableContentChange: { _ in }
        )
    )
    hostingView.frame = NSRect(x: 0, y: 0, width: 300, height: 180)
    settleReplyLayout(hostingView)

    let scrollView = try XCTUnwrap(
        firstDescendant(of: NSScrollView.self, in: hostingView)
    )
    scrollToTop(scrollView)
    XCTAssertFalse(replyIsAtDocumentEnd(scrollView))

    model.consume(
        presentation(
            health: .working,
            turnID: "turn",
            responseRevision: 2
        ),
        responseText: {
            String(repeating: "Updated streamed line.\n", count: 120)
        }
    )
    settleReplyLayout(hostingView)

    XCTAssertTrue(replyIsAtDocumentEnd(scrollView))
    XCTAssertFalse(scrollView.hasVerticalScroller)
    XCTAssertFalse(scrollView.hasHorizontalScroller)
}
```

Expected production mutation caught: removing the message-text follow trigger
leaves the manually displaced viewport at the top.

- [ ] **Step 3: Write the failing Live Voice streaming test**

Add a separate test so the voice projection cannot silently bypass the shared
view behavior:

```swift
func testStreamedVoiceReplyUsesTheSameDocumentEndFollowing() throws {
    let model = ConversationSurfaceModel()
    model.consumeVoice(
        LiveVoicePresentation(
            state: .speaking(muted: false),
            userCaption: nil,
            assistantCaption: LiveVoiceCaption(
                role: .assistant,
                text: String(repeating: "Initial voice line.\n", count: 80),
                isFinal: false,
                wasTruncated: false,
                revision: 1
            )
        )
    )
    let session = PetSession(
        serviceFactory: { fatalError("The surface test does not connect.") },
        preferencesStore: ConversationSurfaceTestPreferencesStore()
    )
    let hostingView = NSHostingView(
        rootView: ConversationSurfaceView(
            session: session,
            liveVoice: session.liveVoice,
            model: model,
            panelState: ConversationPanelViewState(),
            onSubmit: { _ in },
            onStop: {},
            onCollapse: {},
            onContentSizeChange: {},
            onScrollableContentChange: { _ in }
        )
    )
    hostingView.frame = NSRect(x: 0, y: 0, width: 300, height: 180)
    settleReplyLayout(hostingView)

    let scrollView = try XCTUnwrap(
        firstDescendant(of: NSScrollView.self, in: hostingView)
    )
    scrollToTop(scrollView)
    XCTAssertFalse(replyIsAtDocumentEnd(scrollView))

    model.consumeVoice(
        LiveVoicePresentation(
            state: .speaking(muted: false),
            userCaption: nil,
            assistantCaption: LiveVoiceCaption(
                role: .assistant,
                text: String(repeating: "Updated voice line.\n", count: 120),
                isFinal: false,
                wasTruncated: false,
                revision: 2
            )
        )
    )
    settleReplyLayout(hostingView)

    XCTAssertTrue(replyIsAtDocumentEnd(scrollView))
    XCTAssertFalse(scrollView.hasVerticalScroller)
    XCTAssertFalse(scrollView.hasHorizontalScroller)
}
```

Expected production mutation caught: a text-only follow hook or a voice update
that replaces the anchor identity incorrectly leaves this viewport at the
top.

- [ ] **Step 4: Run response tests and verify RED**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/ConversationSurfaceModelTests
```

Expected: both new tests fail at
`XCTAssertTrue(replyIsAtDocumentEnd(scrollView))`; existing response sizing
and indicator assertions still pass.

- [ ] **Step 5: Add one stable bottom anchor and shared follow helper**

In `ConversationSurfaceView.swift`, add near
`ConversationSurfaceSection`:

```swift
private struct ConversationReplyTailID: Hashable {
    let messageID: UUID
}
```

Replace only the reply scroll portion of `thought(_:)`:

```swift
private func thought(_ message: ConversationDisplayMessage) -> some View {
    HStack(spacing: ConversationBubbleMetrics.controlSpacing) {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    replyText(message.text)
                        .background {
                            GeometryReader { geometry in
                                Color.clear.preference(
                                    key: ConversationReplyHeightPreferenceKey.self,
                                    value: [message.id: geometry.size.height]
                                )
                            }
                        }

                    Color.clear
                        .frame(height: 0)
                        .id(ConversationReplyTailID(messageID: message.id))
                }
            }
            .frame(
                maxHeight: ConversationSurfaceMetrics.maximumReplyHeight,
                alignment: .top
            )
            .fixedSize(horizontal: false, vertical: true)
            .onAppear {
                scrollReplyToEnd(proxy, messageID: message.id)
            }
            .onChange(of: message.text) { _, _ in
                scrollReplyToEnd(proxy, messageID: message.id)
            }
        }
    }
    .padding(.horizontal, ConversationBubbleMetrics.horizontalInset)
    .padding(.vertical, ConversationBubbleMetrics.verticalInset)
    .conversationBubble()
    .opacity(message.opacity)
    .accessibilityLabel("Desktop Pet says")
    .accessibilityValue(message.text)
}
```

Add the nonanimated helper inside `ConversationSurfaceView`:

```swift
private func scrollReplyToEnd(
    _ proxy: ScrollViewProxy,
    messageID: UUID
) {
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction) {
        proxy.scrollTo(
            ConversationReplyTailID(messageID: messageID),
            anchor: .bottom
        )
    }
}
```

Do not add mode checks. Ordinary and voice reply text both reach this method
through `ConversationDisplayMessage`.

- [ ] **Step 6: Run focused response and panel tests and verify GREEN**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/ConversationSurfaceModelTests \
  -only-testing:DesktopPetTests/ConversationPanelTests
```

Expected: all selected tests pass, including:

- text and voice reply viewports return to the document end;
- long replies remain capped at 120 points;
- short replies retain intrinsic height;
- both indicators remain disabled;
- passive long replies still accept mouse events;
- compact passive replies remain click-through.

- [ ] **Step 7: Review Task 2 mutations and commit**

Check that each realistic regression is caught:

- remove `.onChange(of: message.text)` -> both new tests fail;
- use a changing/nonstable anchor identity -> voice or text test fails;
- enable indicators -> existing and new assertions fail;
- remove the 120-point cap -> existing long-reply test fails;
- add a text/voice mode branch -> the opposite-mode test fails.

Then run:

```bash
git diff --check
git add \
  DesktopPet/Conversation/ConversationSurfaceView.swift \
  DesktopPetTests/ConversationSurfaceModelTests.swift
git commit -m "fix: follow streaming conversation replies"
```

- [ ] **Step 8: Run the complete repository gate**

Run outside the sandbox:

```bash
./scripts/check
```

Expected:

- voice JavaScript tests pass;
- the full Swift XCTest suite passes with zero failures;
- the universal Release build succeeds;
- all Character tests and type checks pass;
- production bundle verification passes;
- embedded character freshness verification passes.

- [ ] **Step 9: Confirm clean scope and prepare handoff**

Run:

```bash
git status --short
git log --oneline --decorate -4
git diff --check origin/master...HEAD
git diff --stat origin/master...HEAD
```

Expected: no uncommitted files; the diff contains only the design, plan,
composer implementation/tests, and reply implementation/tests.
