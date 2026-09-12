# Unified Conversation Surface Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Keep the previous reply visible until new assistant content replaces it, preserve active interactions across focus loss, and present text and live voice through one composer and one reply surface.

**Architecture:** Keep `PetSession` and `LiveVoiceCoordinator` as separate authoritative text and realtime owners. Add one pure, stateful `ConversationVoiceProjection` that converts bounded voice captions into UI-only composer state and normal `ConversationDisplayMessage` updates, then feed those updates into the existing latest-reply projection and conversation surface. Remove the parallel voice-caption UI and specialized accessibility path after the shared model, controls, and read-only composer support are in place.

**Tech Stack:** Swift 6, Combine, AppKit, SwiftUI, XCTest, command-line Xcode `xcodebuild`

## Global Constraints

- Never launch the Xcode GUI; command-line `xcodebuild` is allowed.
- Do not change the realtime protocol, audio transport, backend, disclosure gate, or teardown ownership.
- Keep voice captions out of `PetSession.composerText`, `PetSession.responseText`, persistence, diagnostics, and text submission.
- Render only the latest assistant reply; do not add transcript history or persistence.
- Replace a retained reply only on the first nonempty content from a newer text or voice assistant response.
- Focus loss collapses only an idle text composer; it must not collapse a waiting text turn or starting, active, or stopping voice session.
- Use one composer bubble and one ordinary reply bubble; add no voice caption, role, response, or failure bubble.
- While voice is active, the composer is read-only and its controls are Microphone and Stop; while inactive, its controls are Send and Start/Retry Voice.
- Display captions as ordinary text without presentation-added role labels or truncation annotations.
- Show only a generic voice failure hint inside the existing composer bubble; never render a raw transport failure as a response.
- Preserve explicit collapse, text stop, mute/unmute, voice stop, retry gates, mirrored layout, scrolling, and latest-reply dismissal.
- Add no dependency, timer, persisted setting, panel, transport observer, or general conversation-history model.
- Follow red-green-refactor TDD and commit after every independently satisfactory task.

---

### Task 1: Retain the Previous Reply During Text Status Changes

**Files:**
- Modify: `DesktopPet/Conversation/ConversationSurfaceModel.swift:75-98`
- Test: `DesktopPetTests/ConversationSurfaceModelTests.swift:213-243`

**Interfaces:**
- Consumes: `ConversationHistoryProjection.visibleMessages(at:)` and `ConversationHistoryProjection.liveStatus`
- Produces: unchanged `ConversationSurfaceModel.messages` and `ConversationSurfaceModel.liveStatus` publications that may coexist

- [ ] **Step 1: Replace the mutually-exclusive status test with the required retention test**

Replace `testLiveStatusTemporarilyOccupiesTheSingleMessageSlot` with:

```swift
func testStatusRetainsLatestReplyUntilNewResponseContentReplacesIt() {
    let scheduler = TestConversationScheduler(
        now: Date(timeIntervalSinceReferenceDate: 9_000)
    )
    let model = ConversationSurfaceModel(scheduler: scheduler)

    model.consume(
        presentation(health: .working, turnID: "a", responseRevision: 1),
        responseText: { "Response A." }
    )
    model.consume(
        presentation(
            health: .ready,
            turnID: nil,
            responseRevision: 1,
            turnStatus: .completed
        ),
        responseText: { "" }
    )

    model.consume(
        presentation(health: .working, turnID: "b", responseRevision: 2),
        responseText: { "" }
    )
    XCTAssertEqual(model.messages.map(\.text), ["Response A."])
    XCTAssertEqual(model.liveStatus?.text, "Thinking…")

    model.consume(
        presentation(health: .working, turnID: "b", responseRevision: 3),
        responseText: { "Response B." }
    )
    XCTAssertEqual(model.messages.map(\.text), ["Response B."])
    XCTAssertNil(model.liveStatus)
}
```

Also add a status-only assertion so an attention state does not erase the
retained response:

```swift
model.consume(
    presentation(
        health: .needsApproval,
        turnID: nil,
        responseRevision: 3
    ),
    responseText: { "" }
)
XCTAssertEqual(model.messages.map(\.text), ["Response B."])
XCTAssertEqual(
    model.liveStatus?.text,
    "Approval needed in the attention panel."
)
```

- [ ] **Step 2: Run the focused test and verify RED**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/ConversationSurfaceModelTests/testStatusRetainsLatestReplyUntilNewResponseContentReplacesIt
```

Expected: FAIL because `ConversationSurfaceModel.refresh()` clears `messages`
whenever `projection.liveStatus` is non-`nil`.

- [ ] **Step 3: Make status and messages independent publications**

Replace the mutually-exclusive branch in `refresh()` with:

```swift
private func refresh() {
    messages = projection.visibleMessages(at: scheduler.now)
    liveStatus = projection.liveStatus

    if state != .composing, state != .waiting {
        state = hasVisibleContent ? .passive : .hidden
    }

    scheduledTransition?.cancel()
    scheduledTransition = nil
    if let date = projection.nextTransition(after: scheduler.now) {
        scheduledTransition = scheduler.schedule(at: date) { [weak self] in
            self?.refresh()
        }
    }
}
```

Do not change `ConversationHistoryProjection`: it already retains the old
message when `PetSession.send()` resets the response text and revision.

- [ ] **Step 4: Run the focused projection and surface-model suites**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/ConversationProjectionTests \
  -only-testing:DesktopPetTests/ConversationSurfaceModelTests
```

Expected: PASS. Confirm the waiting interaction continues to suppress the
duplicate live-status bubble in `ConversationSurfaceView` while the retained
reply remains rendered.

- [ ] **Step 5: Review and commit the reply-retention chunk**

Run:

```bash
git diff --check
git diff -- DesktopPet/Conversation/ConversationSurfaceModel.swift DesktopPetTests/ConversationSurfaceModelTests.swift
git add DesktopPet/Conversation/ConversationSurfaceModel.swift DesktopPetTests/ConversationSurfaceModelTests.swift
git commit -m "fix: retain reply while turn is pending"
```

---

### Task 2: Collapse Only an Idle Text Composer on Focus Loss

**Files:**
- Modify: `DesktopPet/Conversation/ConversationPanelController.swift:43-63,151-164`
- Test: `DesktopPetTests/ConversationPanelTests.swift:40-76,163-225,262-291`

**Interfaces:**
- Consumes: `ConversationSurfaceState` and `LiveVoicePresentation.blocksTyping`
- Produces: `ConversationPanelFocusLossPolicy.shouldCollapse(surfaceState:voiceBlocksTyping:) -> Bool`

- [ ] **Step 1: Add a failing pure focus-loss policy test**

Add:

```swift
func testFocusLossCollapsesOnlyIdleTextComposition() {
    XCTAssertTrue(
        ConversationPanelFocusLossPolicy.shouldCollapse(
            surfaceState: .composing,
            voiceBlocksTyping: false
        )
    )

    for state in [
        ConversationSurfaceState.hidden,
        .passive,
        .waiting,
    ] {
        XCTAssertFalse(
            ConversationPanelFocusLossPolicy.shouldCollapse(
                surfaceState: state,
                voiceBlocksTyping: false
            )
        )
    }

    XCTAssertFalse(
        ConversationPanelFocusLossPolicy.shouldCollapse(
            surfaceState: .composing,
            voiceBlocksTyping: true
        )
    )
}
```

Update the two current voice focus-loss tests to require the active composer to
remain present:

```swift
XCTAssertEqual(fixture.controller.surfaceSnapshot.state, .composing)
XCTAssertTrue(fixture.controller.isVisible)
XCTAssertNotEqual(fixture.voice.state, .stopping)
XCTAssertTrue(fixture.voice.presentation.blocksTyping)
```

Use those assertions in both
`testPanelKeyLossDoesNotHideConnectingLiveVoice` and
`testAppDeactivationDoesNotHideConnectingLiveVoice`.

- [ ] **Step 2: Add the submitted-turn regression test**

Add:

```swift
func testFocusLossKeepsSubmittedTurnAndWaitingControlVisible() async throws {
    let service = ConversationPanelTestService(startedThreadIDs: ["task"])
    let session = makeConversationPanelSession(service: service)
    await session.connect()
    session.composerText = "First turn"
    XCTAssertTrue(await session.send())
    await service.emit(
        .agentDelta(
            threadId: "task",
            turnId: "turn",
            itemId: "message",
            delta: "Previous reply."
        )
    )
    await service.emit(
        .turnCompleted(
            threadId: "task",
            turnId: "turn",
            status: .completed,
            message: nil
        )
    )

    let existingPanels = Set(
        NSApp.windows.compactMap {
            ($0 as? ConversationPanel).map(ObjectIdentifier.init)
        }
    )
    let controller = ConversationPanelController(session: session)
    defer { controller.dispose() }
    controller.activateFromCharacter()
    let panel = try XCTUnwrap(
        NSApp.windows.compactMap { $0 as? ConversationPanel }.first {
            !existingPanels.contains(ObjectIdentifier($0))
        }
    )
    controller.activateFromCharacter()

    session.composerText = "Keep working"
    XCTAssertTrue(await session.send())
    controller.activateFromCharacter()
    XCTAssertEqual(controller.surfaceSnapshot.state, .waiting)

    NotificationCenter.default.post(
        name: NSWindow.didResignKeyNotification,
        object: panel
    )

    XCTAssertEqual(controller.surfaceSnapshot.state, .waiting)
    XCTAssertTrue(controller.isVisible)
    XCTAssertFalse(controller.surfaceSnapshot.latestReplyIsDismissing)
}
```

- [ ] **Step 3: Run the panel tests and verify RED**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/ConversationPanelTests
```

Expected: compile failure because `ConversationPanelFocusLossPolicy` does not
exist, followed by behavioral failures under the current broad collapse guard.

- [ ] **Step 4: Add the narrow policy and use it at the notification boundary**

Add beside the other pure panel policies:

```swift
enum ConversationPanelFocusLossPolicy {
    static func shouldCollapse(
        surfaceState: ConversationSurfaceState,
        voiceBlocksTyping: Bool
    ) -> Bool {
        surfaceState == .composing && !voiceBlocksTyping
    }
}
```

Replace the guard in `collapseFromFocusLoss()` with:

```swift
private func collapseFromFocusLoss() {
    guard
        !disposed,
        ConversationPanelFocusLossPolicy.shouldCollapse(
            surfaceState: model.state,
            voiceBlocksTyping: session.liveVoice.presentation.blocksTyping
        )
    else { return }

    collapseSurface(resignKey: false)
    guard !session.keepsLatestReplyVisible else { return }
    model.dismissLatestReply()
    updatePanelPresentation()
}
```

Do not change `collapse()` or `collapseSurface(resignKey:)`; explicit collapse
continues to use the existing behavior.

- [ ] **Step 5: Run focused controller tests**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/ConversationPanelTests \
  -only-testing:DesktopPetTests/ConversationComposerTests
```

Expected: PASS, including the existing completed-reply dismissal tests because
an activated completed reply is idle `.composing`.

- [ ] **Step 6: Review and commit the focus-loss chunk**

Run:

```bash
git diff --check
git diff -- DesktopPet/Conversation/ConversationPanelController.swift DesktopPetTests/ConversationPanelTests.swift
git add DesktopPet/Conversation/ConversationPanelController.swift DesktopPetTests/ConversationPanelTests.swift
git commit -m "fix: keep active conversations visible on focus loss"
```

---

### Task 3: Project Live Voice into UI-Only Composer and Reply Updates

**Files:**
- Create: `DesktopPet/Conversation/ConversationVoiceProjection.swift`
- Create: `DesktopPetTests/ConversationVoiceProjectionTests.swift`

**Interfaces:**
- Consumes: `LiveVoicePresentation`, bounded `LiveVoiceCaption` values, and a caller-supplied `Date`
- Produces:
  - `ConversationVoiceComposerPresentation`
  - `ConversationVoiceProjection.composer`
  - `ConversationVoiceProjection.consume(_:now:) -> ConversationDisplayMessage?`

- [ ] **Step 1: Write failing turn-transition tests**

Create `DesktopPetTests/ConversationVoiceProjectionTests.swift` with:

```swift
import XCTest
@testable import DesktopPet

final class ConversationVoiceProjectionTests: XCTestCase {
    func testProjectsAlternatingVoiceTurnsIntoComposerAndStableReplyUpdates() throws {
        var projection = ConversationVoiceProjection()
        let start = Date(timeIntervalSinceReferenceDate: 10_000)

        XCTAssertNil(
            projection.consume(presentation(.requestingPermission), now: start)
        )
        XCTAssertEqual(
            projection.composer,
            .voice(
                text: "",
                status: "Requesting microphone permission…"
            )
        )

        let userDelta = caption(.user, "Can you", revision: 1)
        XCTAssertNil(
            projection.consume(
                presentation(
                    .listening(muted: false),
                    user: userDelta
                ),
                now: start.addingTimeInterval(1)
            )
        )
        XCTAssertEqual(
            projection.composer,
            .voice(text: "Can you", status: nil)
        )

        let assistantDelta = caption(.assistant, "Yes", revision: 1)
        let firstReply = try XCTUnwrap(
            projection.consume(
                presentation(
                    .speaking(muted: false),
                    user: caption(
                        .user,
                        "Can you help?",
                        isFinal: true,
                        revision: 2
                    ),
                    assistant: assistantDelta
                ),
                now: start.addingTimeInterval(2)
            )
        )
        XCTAssertEqual(projection.composer, .voice(text: "", status: nil))
        XCTAssertEqual(firstReply.text, "Yes")
        XCTAssertNil(firstReply.finalizedAt)

        let finalizedReply = try XCTUnwrap(
            projection.consume(
                presentation(
                    .speaking(muted: false),
                    user: caption(
                        .user,
                        "Can you help?",
                        isFinal: true,
                        revision: 2
                    ),
                    assistant: caption(
                        .assistant,
                        "Yes, I can.",
                        isFinal: true,
                        revision: 2
                    )
                ),
                now: start.addingTimeInterval(3)
            )
        )
        XCTAssertEqual(finalizedReply.id, firstReply.id)
        XCTAssertEqual(finalizedReply.text, "Yes, I can.")
        XCTAssertEqual(
            finalizedReply.finalizedAt,
            start.addingTimeInterval(3)
        )

        XCTAssertNil(
            projection.consume(
                presentation(
                    .listening(muted: false),
                    user: caption(.user, "Next", revision: 3),
                    assistant: caption(
                        .assistant,
                        "Yes, I can.",
                        isFinal: true,
                        revision: 2
                    )
                ),
                now: start.addingTimeInterval(4)
            )
        )
        XCTAssertEqual(
            projection.composer,
            .voice(text: "Next", status: nil)
        )

        let secondReply = try XCTUnwrap(
            projection.consume(
                presentation(
                    .speaking(muted: false),
                    user: caption(.user, "Next", revision: 3),
                    assistant: caption(
                        .assistant,
                        "Another answer",
                        revision: 3
                    )
                ),
                now: start.addingTimeInterval(5)
            )
        )
        XCTAssertNotEqual(secondReply.id, firstReply.id)
        XCTAssertEqual(secondReply.text, "Another answer")

        XCTAssertNil(
            projection.consume(
                presentation(.idle),
                now: start.addingTimeInterval(6)
            )
        )
        XCTAssertEqual(projection.composer, .text(failureHint: nil))
    }

    func testFailureUsesGenericHintAndNeverProjectsRawError() {
        var projection = ConversationVoiceProjection()
        let raw = "private transport failure 123"

        XCTAssertNil(
            projection.consume(
                presentation(
                    .failed(
                        VoiceFailure(
                            message: raw,
                            retryGate: .allowed
                        )
                    )
                ),
                now: Date()
            )
        )

        XCTAssertEqual(
            projection.composer,
            .text(
                failureHint: "Live Voice ended. Continue typing or retry."
            )
        )
        XCTAssertFalse(String(describing: projection.composer).contains(raw))
    }

    func testCaptionTextIsProjectedWithoutRoleOrTruncationFormatting() throws {
        var projection = ConversationVoiceProjection()
        let boundedText = "Bounded caption…"
        let message = try XCTUnwrap(
            projection.consume(
                presentation(
                    .speaking(muted: false),
                    assistant: LiveVoiceCaption(
                        role: .assistant,
                        text: boundedText,
                        isFinal: true,
                        wasTruncated: true,
                        revision: 1
                    )
                ),
                now: Date()
            )
        )

        XCTAssertEqual(message.text, boundedText)
        XCTAssertFalse(message.text.contains("Desktop Pet"))
        XCTAssertFalse(message.text.contains("(truncated)"))
    }

    private func presentation(
        _ state: LiveVoiceState,
        user: LiveVoiceCaption? = nil,
        assistant: LiveVoiceCaption? = nil
    ) -> LiveVoicePresentation {
        LiveVoicePresentation(
            state: state,
            userCaption: user,
            assistantCaption: assistant
        )
    }

    private func caption(
        _ role: RealtimeTranscriptRole,
        _ text: String,
        isFinal: Bool = false,
        revision: UInt64
    ) -> LiveVoiceCaption {
        LiveVoiceCaption(
            role: role,
            text: text,
            isFinal: isFinal,
            wasTruncated: false,
            revision: revision
        )
    }
}
```

- [ ] **Step 2: Run the new test target and verify RED**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/ConversationVoiceProjectionTests
```

Expected: compile failure because the projection types do not exist.

- [ ] **Step 3: Implement the pure composer presentation and projection**

Create `DesktopPet/Conversation/ConversationVoiceProjection.swift`:

```swift
import Foundation

enum ConversationVoiceComposerPresentation: Equatable, Sendable {
    case text(failureHint: String?)
    case voice(text: String, status: String?)

    var isVoiceActive: Bool {
        if case .voice = self { return true }
        return false
    }

    var displayText: String {
        switch self {
        case .text:
            ""
        case let .voice(text, status):
            text.isEmpty ? status ?? "" : text
        }
    }

    var failureHint: String? {
        guard case let .text(failureHint) = self else { return nil }
        return failureHint
    }
}

struct ConversationVoiceProjection {
    private static let failureHint =
        "Live Voice ended. Continue typing or retry."

    private(set) var composer:
        ConversationVoiceComposerPresentation = .text(failureHint: nil)

    private var sessionIsActive = false
    private var observedUserRevision: UInt64?
    private var observedAssistantRevision: UInt64?
    private var activeRole: RealtimeTranscriptRole?
    private var assistantMessage: ConversationDisplayMessage?

    mutating func consume(
        _ presentation: LiveVoicePresentation,
        now: Date
    ) -> ConversationDisplayMessage? {
        switch presentation.state {
        case .unavailable, .idle:
            leaveVoice(failureHint: nil)
            return nil
        case .failed:
            leaveVoice(failureHint: Self.failureHint)
            return nil
        case .requestingPermission, .connecting, .listening, .speaking,
            .stopping:
            beginVoiceIfNeeded()
        }

        let userChanged = Self.changedRevision(
            presentation.userCaption?.revision,
            observed: &observedUserRevision
        )
        let assistantChanged = Self.changedRevision(
            presentation.assistantCaption?.revision,
            observed: &observedAssistantRevision
        )

        if assistantChanged, let caption = presentation.assistantCaption {
            return consumeAssistant(caption, now: now)
        }

        if userChanged, let caption = presentation.userCaption {
            activeRole = .user
            composer = .voice(text: caption.text, status: nil)
            return nil
        }

        if presentation.assistantIsSpeaking {
            composer = .voice(text: "", status: nil)
            return nil
        }

        if case let .voice(text, _) = composer, !text.isEmpty {
            composer = .voice(text: text, status: nil)
        } else {
            composer = .voice(
                text: "",
                status: statusText(for: presentation.state)
            )
        }
        return nil
    }

    private mutating func beginVoiceIfNeeded() {
        guard !sessionIsActive else { return }
        sessionIsActive = true
        observedUserRevision = nil
        observedAssistantRevision = nil
        activeRole = nil
        assistantMessage = nil
    }

    private mutating func leaveVoice(failureHint: String?) {
        sessionIsActive = false
        observedUserRevision = nil
        observedAssistantRevision = nil
        activeRole = nil
        assistantMessage = nil
        composer = .text(failureHint: failureHint)
    }

    private static func changedRevision(
        _ revision: UInt64?,
        observed: inout UInt64?
    ) -> Bool {
        defer { observed = revision }
        guard let revision else { return false }
        return revision != observed
    }

    private mutating func consumeAssistant(
        _ caption: LiveVoiceCaption,
        now: Date
    ) -> ConversationDisplayMessage? {
        guard !caption.text.isEmpty else { return nil }
        composer = .voice(text: "", status: nil)

        var message: ConversationDisplayMessage
        if activeRole == .assistant, let existing = assistantMessage {
            message = existing
            message.text = caption.text
            message.finalizedAt = caption.isFinal ? now : nil
        } else {
            message = ConversationDisplayMessage(
                id: UUID(),
                text: caption.text,
                createdAt: now,
                finalizedAt: caption.isFinal ? now : nil,
                opacity: 1
            )
        }
        activeRole = .assistant
        assistantMessage = message
        return message
    }

    private func statusText(for state: LiveVoiceState) -> String? {
        switch state {
        case .requestingPermission:
            "Requesting microphone permission…"
        case .connecting:
            "Connecting Live Voice…"
        case let .listening(muted):
            muted ? "Microphone muted" : "Listening…"
        case .stopping:
            "Stopping Live Voice…"
        case .speaking, .unavailable, .idle, .failed:
            nil
        }
    }
}
```

Keep `changedRevision` static so its `inout` parameter does not overlap a
mutating borrow of `self`. Do not replace the revision comparison with a timer
or inferred transcript-completion delay.

- [ ] **Step 4: Run projection tests and inspect the public surface**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/ConversationVoiceProjectionTests
```

Expected: PASS. Confirm the new file imports only Foundation and depends only
on existing value types.

- [ ] **Step 5: Review and commit the pure projection**

Run:

```bash
git diff --check
git diff -- DesktopPet/Conversation/ConversationVoiceProjection.swift DesktopPetTests/ConversationVoiceProjectionTests.swift
git add DesktopPet/Conversation/ConversationVoiceProjection.swift DesktopPetTests/ConversationVoiceProjectionTests.swift
git commit -m "feat: project voice into conversation content"
```

---

### Task 4: Feed Voice Replies Through the Existing Latest-Reply Lifecycle

**Files:**
- Modify: `DesktopPet/Conversation/ConversationProjection.swift:9-117`
- Modify: `DesktopPet/Conversation/ConversationSurfaceModel.swift:31-98`
- Test: `DesktopPetTests/ConversationProjectionTests.swift`
- Test: `DesktopPetTests/ConversationSurfaceModelTests.swift`

**Interfaces:**
- Consumes: `ConversationVoiceProjection.consume(_:now:)`
- Produces:
  - `ConversationHistoryProjection.presentLatest(_:)`
  - `ConversationSurfaceModel.voiceComposer`
  - `ConversationSurfaceModel.consumeVoice(_:)`

- [ ] **Step 1: Add failing latest-reply projection tests**

Add to `ConversationProjectionTests`:

```swift
func testPresentedVoiceReplyUsesExistingDismissalAndTextReplacementLifecycle() throws {
    var projection = ConversationHistoryProjection()
    let start = Date(timeIntervalSinceReferenceDate: 11_000)
    let voice = ConversationDisplayMessage(
        id: UUID(),
        text: "Voice reply.",
        createdAt: start,
        finalizedAt: start,
        opacity: 1
    )

    projection.presentLatest(voice)
    XCTAssertEqual(
        projection.visibleMessages(at: start).map(\.text),
        ["Voice reply."]
    )
    XCTAssertTrue(projection.requestLatestDismissal(at: start))
    XCTAssertNotNil(
        projection.nextTransition(after: start)
    )
    XCTAssertTrue(projection.cancelLatestDismissal())

    projection.consume(
        state(
            taskID: "task",
            turnID: "text-turn",
            revision: 1
        ),
        responseText: { "New text reply." },
        now: start.addingTimeInterval(1)
    )
    XCTAssertEqual(
        projection.visibleMessages(
            at: start.addingTimeInterval(1)
        ).map(\.text),
        ["New text reply."]
    )
}
```

Add to `ConversationSurfaceModelTests`:

```swift
func testVoiceContentReplacesLatestReplyAndStopRetainsFinalVoiceReply() {
    let scheduler = TestConversationScheduler(
        now: Date(timeIntervalSinceReferenceDate: 12_000)
    )
    let model = ConversationSurfaceModel(scheduler: scheduler)

    model.consume(
        presentation(
            health: .ready,
            turnID: nil,
            responseRevision: 1,
            turnStatus: .completed
        ),
        responseText: { "Old text reply." }
    )
    model.consumeVoice(
        LiveVoicePresentation(
            state: .listening(muted: false),
            userCaption: LiveVoiceCaption(
                role: .user,
                text: "Question",
                isFinal: true,
                wasTruncated: false,
                revision: 1
            ),
            assistantCaption: nil
        )
    )
    XCTAssertEqual(model.messages.map(\.text), ["Old text reply."])
    XCTAssertEqual(
        model.voiceComposer,
        .voice(text: "Question", status: nil)
    )

    model.consumeVoice(
        LiveVoicePresentation(
            state: .speaking(muted: false),
            userCaption: nil,
            assistantCaption: LiveVoiceCaption(
                role: .assistant,
                text: "New voice reply.",
                isFinal: true,
                wasTruncated: false,
                revision: 1
            )
        )
    )
    XCTAssertEqual(model.messages.map(\.text), ["New voice reply."])

    model.consumeVoice(
        LiveVoicePresentation(
            state: .idle,
            userCaption: nil,
            assistantCaption: nil
        )
    )
    XCTAssertEqual(model.voiceComposer, .text(failureHint: nil))
    XCTAssertEqual(model.messages.map(\.text), ["New voice reply."])
}
```

- [ ] **Step 2: Run projection/model tests and verify RED**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/ConversationProjectionTests \
  -only-testing:DesktopPetTests/ConversationSurfaceModelTests
```

Expected: compile failures because the new consumption interfaces do not
exist.

- [ ] **Step 3: Let the existing history projection accept one external latest reply**

Add:

```swift
mutating func presentLatest(_ message: ConversationDisplayMessage) {
    responseMessageID = nil
    messages = [message]
}
```

Place it beside `visibleMessages(at:)`. Do not create a second dismissal
implementation: the existing `requestLatestDismissal`, cancellation, opacity,
expiration, and scheduling logic must operate on the voice message now stored
in `messages`.

- [ ] **Step 4: Add voice consumption to the surface model**

Add stored state:

```swift
@Published private(set) var voiceComposer:
    ConversationVoiceComposerPresentation = .text(failureHint: nil)

private var voiceProjection = ConversationVoiceProjection()
private var taskID: String?
```

At the start of ordinary `consume`, reset only voice presentation state on task
replacement:

```swift
if taskID != presentation.taskID {
    taskID = presentation.taskID
    voiceProjection = ConversationVoiceProjection()
    voiceComposer = voiceProjection.composer
}
```

Add:

```swift
func consumeVoice(_ presentation: LiveVoicePresentation) {
    guard !isDisposed else { return }
    if let reply = voiceProjection.consume(
        presentation,
        now: scheduler.now
    ) {
        projection.presentLatest(reply)
    }
    voiceComposer = voiceProjection.composer
    refresh()
}
```

Reset `voiceProjection`, `voiceComposer`, and `taskID` in `dispose()`. Keep
`messages` sourced only from `ConversationHistoryProjection`; do not maintain a
second voice message array in the model.

- [ ] **Step 5: Add the cross-mode replacement assertion**

Extend the surface-model test after the retained voice reply:

```swift
model.consume(
    presentation(
        health: .working,
        turnID: "text-turn",
        responseRevision: 2
    ),
    responseText: { "" }
)
XCTAssertEqual(model.messages.map(\.text), ["New voice reply."])

model.consume(
    presentation(
        health: .working,
        turnID: "text-turn",
        responseRevision: 3
    ),
    responseText: { "Newest text reply." }
)
XCTAssertEqual(model.messages.map(\.text), ["Newest text reply."])
```

- [ ] **Step 6: Run all conversation projection tests**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/ConversationProjectionTests \
  -only-testing:DesktopPetTests/ConversationVoiceProjectionTests \
  -only-testing:DesktopPetTests/ConversationSurfaceModelTests
```

Expected: PASS.

- [ ] **Step 7: Review and commit the shared latest-reply integration**

Run:

```bash
git diff --check
git diff -- DesktopPet/Conversation/ConversationProjection.swift DesktopPet/Conversation/ConversationSurfaceModel.swift DesktopPetTests/ConversationProjectionTests.swift DesktopPetTests/ConversationSurfaceModelTests.swift
git add DesktopPet/Conversation/ConversationProjection.swift DesktopPet/Conversation/ConversationSurfaceModel.swift DesktopPetTests/ConversationProjectionTests.swift DesktopPetTests/ConversationSurfaceModelTests.swift
git commit -m "feat: share latest reply across text and voice"
```

---

### Task 5: Replace the Parallel Voice UI with the Shared Composer and Reply

**Files:**
- Modify: `DesktopPet/Conversation/ConversationComposer.swift:109-225`
- Modify: `DesktopPet/Conversation/ConversationLiveVoiceControls.swift`
- Modify: `DesktopPet/Conversation/ConversationSurfaceView.swift`
- Modify: `DesktopPet/Conversation/ConversationPanelController.swift:84-95,118-136,315-353`
- Modify: `DesktopPet/Conversation/ConversationAccessibility.swift`
- Modify: `DesktopPetTests/ConversationComposerTests.swift`
- Modify: `DesktopPetTests/ConversationLiveVoiceControlsTests.swift`
- Modify: `DesktopPetTests/ConversationAccessibilityTests.swift`
- Modify: `DesktopPetTests/ConversationPanelTests.swift:40-76`
- Modify: `DesktopPetTests/DesktopPetMenuControllerTests.swift:137-168`
- Test: `DesktopPetTests/PetSessionTests.swift:90-130`

**Interfaces:**
- Consumes:
  - `ConversationSurfaceModel.voiceComposer`
  - `ConversationLiveVoiceControlPolicy.microphone(presentation:eligibility:)`
  - `ConversationLiveVoiceControlPolicy.activeControls(presentation:eligibility:)`
- Produces:
  - `ConversationLiveVoiceControlPolicy.composerControls(presentation:eligibility:)`
  - read-only configuration on `ConversationComposerTextView`
  - one accessibility announcement path through `ConversationDisplayMessage`

- [ ] **Step 1: Rewrite control-policy tests for the unified composer contract**

Keep all existing eligibility-help assertions, but replace expectations for
starting, active, stopping, and failed states with:

```swift
func testComposerControlsReplaceSendCompanionWithMicrophoneAndStopDuringVoice() {
    XCTAssertEqual(
        composerControls(.idle).map(\.action),
        [.start]
    )
    XCTAssertEqual(
        composerControls(.requestingPermission).map(\.action),
        [.mute, .end]
    )
    XCTAssertEqual(
        composerControls(.connecting).map(\.action),
        [.mute, .end]
    )
    XCTAssertEqual(
        composerControls(.listening(muted: false)).map(\.action),
        [.mute, .end]
    )
    XCTAssertEqual(
        composerControls(.speaking(muted: true)).map(\.action),
        [.unmute, .end]
    )
    XCTAssertEqual(
        composerControls(.stopping).map(\.action),
        [.mute, .end]
    )

    XCTAssertFalse(composerControls(.requestingPermission)[0].isEnabled)
    XCTAssertTrue(composerControls(.requestingPermission)[1].isEnabled)
    XCTAssertFalse(composerControls(.stopping)[0].isEnabled)
    XCTAssertFalse(composerControls(.stopping)[1].isEnabled)
}

func testFailedVoiceReturnsToSendAndRetryControls() {
    let failed = LiveVoiceState.failed(
        VoiceFailure(
            message: "private failure",
            retryGate: .allowed
        )
    )
    let controls = composerControls(failed)

    XCTAssertEqual(controls.map(\.action), [.retry])
    XCTAssertEqual(controls.map(\.label), ["Retry Voice"])
    XCTAssertTrue(controls[0].isEnabled)
}
```

Add the test helper:

```swift
private func composerControls(
    _ state: LiveVoiceState,
    eligibility: VoiceStartEligibility = .eligible(
        threadID: "thread-1"
    )
) -> [ConversationLiveVoiceControl] {
    ConversationLiveVoiceControlPolicy.composerControls(
        presentation: presentation(state),
        eligibility: eligibility
    )
}
```

Delete tests for `ConversationLiveVoiceCaptionLayout`,
`ConversationLiveVoiceFailureLayout`, and
`ConversationLiveVoicePresentationFormatting`; those types are removed with
the duplicate surfaces.

- [ ] **Step 2: Add failing read-only composer tests**

Add to `ConversationComposerTests`:

```swift
@MainActor
func testReadOnlyComposerDisplaysVoiceTextWithoutAcceptingEdits() throws {
    let view = ConversationComposerTextView(
        text: .constant("Recognized speech"),
        height: .constant(ConversationBubbleMetrics.appKitLineHeight),
        focusRequest: 0,
        canFocus: false,
        isEditable: false,
        accessibilityLabel: "Live Voice transcript",
        onSubmit: { XCTFail("Read-only voice text must not submit.") },
        onCancel: {}
    )
    let host = NSHostingView(rootView: view)
    host.layoutSubtreeIfNeeded()
    let textView = try XCTUnwrap(
        firstDescendant(of: NSTextView.self, in: host)
    )

    XCTAssertEqual(textView.string, "Recognized speech")
    XCTAssertFalse(textView.isEditable)
    XCTAssertFalse(textView.isSelectable)
    XCTAssertEqual(
        textView.accessibilityLabel(),
        "Live Voice transcript"
    )
}
```

Add a private recursive `firstDescendant` helper matching the existing helper
in `ConversationSurfaceModelTests`.

- [ ] **Step 3: Add the failing ordinary-accessibility ownership test**

Remove `LiveVoiceCaptionAnnouncement`,
`LiveVoiceCaptionAnnouncementTracker`, and their role-specific formatting
tests. Add:

```swift
func testFinalVoiceReplyUsesOrdinaryMessageAnnouncementExactlyOnce() throws {
    var voice = ConversationVoiceProjection()
    var tracker = ConversationAccessibilityAnnouncementTracker()
    let now = Date(timeIntervalSinceReferenceDate: 13_000)

    let streaming = try XCTUnwrap(
        voice.consume(
            LiveVoicePresentation(
                state: .speaking(muted: false),
                userCaption: nil,
                assistantCaption: LiveVoiceCaption(
                    role: .assistant,
                    text: "Streaming",
                    isFinal: false,
                    wasTruncated: false,
                    revision: 1
                )
            ),
            now: now
        )
    )
    XCTAssertTrue(tracker.newAnnouncements(in: [streaming]).isEmpty)

    let final = try XCTUnwrap(
        voice.consume(
            LiveVoicePresentation(
                state: .speaking(muted: false),
                userCaption: nil,
                assistantCaption: LiveVoiceCaption(
                    role: .assistant,
                    text: "Streaming complete.",
                    isFinal: true,
                    wasTruncated: false,
                    revision: 2
                )
            ),
            now: now.addingTimeInterval(1)
        )
    )
    XCTAssertEqual(
        tracker.newAnnouncements(in: [final]),
        ["Streaming complete."]
    )
    XCTAssertTrue(tracker.newAnnouncements(in: [final]).isEmpty)
}
```

- [ ] **Step 4: Run the focused tests and verify RED**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/ConversationComposerTests \
  -only-testing:DesktopPetTests/ConversationLiveVoiceControlsTests \
  -only-testing:DesktopPetTests/ConversationAccessibilityTests \
  -only-testing:DesktopPetTests/ConversationPanelTests
```

Expected: compile failures for the new editor and control interfaces, followed
by failures from the old specialized voice presentation.

- [ ] **Step 5: Make the existing AppKit composer support a read-only presentation**

Add defaulted properties to `ConversationComposerTextView`:

```swift
let isEditable: Bool
let accessibilityLabel: String
```

Add an explicit initializer so existing text call sites remain concise:

```swift
init(
    text: Binding<String>,
    height: Binding<CGFloat>,
    focusRequest: Int,
    canFocus: Bool,
    isEditable: Bool = true,
    accessibilityLabel: String = "Message Desktop Pet",
    onSubmit: @escaping () -> Void,
    onCancel: @escaping () -> Void
) {
    _text = text
    _height = height
    self.focusRequest = focusRequest
    self.canFocus = canFocus
    self.isEditable = isEditable
    self.accessibilityLabel = accessibilityLabel
    self.onSubmit = onSubmit
    self.onCancel = onCancel
}
```

In both `makeNSView` and `updateNSView`, apply:

```swift
textView.isEditable = isEditable
textView.isSelectable = isEditable
textView.setAccessibilityLabel(accessibilityLabel)
```

Guard the delegate writeback:

```swift
guard parent.isEditable else { return }
```

Keep height measurement active for read-only captions.

- [ ] **Step 6: Define one composer control policy**

Keep `ConversationLiveVoiceAction` and `ConversationLiveVoiceControl`. Remove
the two voice-only layout enums and
`ConversationLiveVoicePresentationFormatting`.

Implement:

```swift
static func composerControls(
    presentation: LiveVoicePresentation,
    eligibility: VoiceStartEligibility
) -> [ConversationLiveVoiceControl] {
    presentation.blocksTyping
        ? activeControls(
            presentation: presentation,
            eligibility: eligibility
        )
        : [
            microphone(
                presentation: presentation,
                eligibility: eligibility
            ),
        ]
}
```

Change `microphone` so requesting, connecting, and stopping return a disabled
microphone-shaped control rather than reusing the stop action:

```swift
private static func pendingMicrophoneControl(
    help: String
) -> ConversationLiveVoiceControl {
    ConversationLiveVoiceControl(
        action: .mute,
        label: "Microphone",
        systemImage: "mic.fill",
        isEnabled: false,
        help: help
    )
}
```

For `.failed`, always return the Retry Voice control, disabling it and using
the reconnect help when `retryGate == .reconnectRequired`. Preserve the
existing eligibility help for other disabled starts and retries.

Make `activeControls` return:

```swift
case .requestingPermission:
    [pendingMicrophoneControl(
        help: "Waiting for microphone permission."
    ), stopControl(enabled: true)]
case .connecting:
    [pendingMicrophoneControl(
        help: "Live Voice is connecting."
    ), stopControl(enabled: true)]
case let .listening(muted), let .speaking(muted):
    [muted ? unmuteControl() : muteControl(), stopControl(enabled: true)]
case .stopping:
    [pendingMicrophoneControl(
        help: "Live Voice is stopping."
    ), stopControl(enabled: false)]
case .failed:
    [microphone(presentation: presentation, eligibility: eligibility)]
case .unavailable, .idle:
    []
```

Rename the user-facing end control to `Stop Voice`, keeping action `.end` and
the existing stop icon. Update the corresponding menu test label. Do not rename
the transport or coordinator `end` APIs.

- [ ] **Step 7: Wire the voice projection into the panel controller and remove duplicate announcements**

After the initial text `model.consume`, add:

```swift
model.consumeVoice(session.liveVoice.presentation)
```

In the live-voice presentation sink, replace the specialized announcement loop
with:

```swift
self.model.consumeVoice(presentation)
self.updatePanelPresentation()
self.refitAndPosition()
```

Remove `liveVoiceCaptionAnnouncementTracker` from the controller. Reduce
`ConversationAccessibilityAnnouncing` to:

```swift
@MainActor
protocol ConversationAccessibilityAnnouncing: AnyObject {
    func announce(_ message: String)
}
```

Delete the specialized voice announcement structs, formatter overload, default
protocol extension, and `SystemConversationAccessibilityAnnouncer.announceVoice`.
The existing `model.$messages` subscription becomes the one assistant
announcement owner.

- [ ] **Step 8: Render one interaction surface in `ConversationSurfaceView`**

Change the interaction section to:

```swift
case .interaction:
    if model.state == .composing {
        composer
    } else if model.state == .waiting {
        waiting
    }
```

Rebuild `composer` as one `.conversationBubble()` containing:

1. Generic secondary failure text when
   `model.voiceComposer.failureHint != nil` and the editable draft is empty.
2. The existing `ConversationComposerTextView`.
3. Send plus Start/Retry Voice when voice is inactive.
4. Microphone plus Stop when voice is active.

Use this read-only binding while active:

```swift
private var voiceComposerText: Binding<String> {
    Binding(
        get: { model.voiceComposer.displayText },
        set: { _ in }
    )
}
```

Pass:

```swift
text: model.voiceComposer.isVoiceActive
    ? voiceComposerText
    : $session.composerText,
canFocus:
    !model.voiceComposer.isVoiceActive
    && panelState.canFocusComposer,
isEditable: !model.voiceComposer.isVoiceActive,
accessibilityLabel: model.voiceComposer.isVoiceActive
    ? "Live Voice transcript"
    : "Message Desktop Pet"
```

When voice is inactive and `composerAvailability` is unavailable, retain the
existing information label and Start/Retry Voice control. When active, bypass
that ordinary availability label and always show the read-only composer with
`ConversationLiveVoiceControlPolicy.composerControls`.

Delete:

- `liveVoiceSurface`
- `liveVoiceFailureSurface`
- `captionRow`
- `liveVoiceFailureMessage`
- `liveVoiceStatus`
- `showsComposerMicrophone`
- voice-specific viewport and formatting calls

Keep `voiceControlButton` and `perform(_:)`. Replace
`.onChange(of: liveVoice.presentation)` with
`.onChange(of: model.voiceComposer)`. Remove `voiceBlocksTyping` from
`ConversationComposerInputs` and its obsolete unavailable branch/test; voice
editability now belongs to the shared presentation.

Set `hasBubbleContent` from messages, status, composing, and waiting only. Do
not make raw `LiveVoicePresentation` another layout owner.

- [ ] **Step 9: Run the full conversation and menu test slice**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/ConversationAccessibilityTests \
  -only-testing:DesktopPetTests/ConversationComposerTests \
  -only-testing:DesktopPetTests/ConversationLiveVoiceControlsTests \
  -only-testing:DesktopPetTests/ConversationPanelTests \
  -only-testing:DesktopPetTests/ConversationProjectionTests \
  -only-testing:DesktopPetTests/ConversationSurfaceModelTests \
  -only-testing:DesktopPetTests/ConversationVoiceProjectionTests \
  -only-testing:DesktopPetTests/DesktopPetMenuControllerTests \
  -only-testing:DesktopPetTests/PetSessionTests
```

Expected: PASS.

- [ ] **Step 10: Confirm the duplicate UI and announcement paths are gone**

Run:

```bash
rg -n "liveVoiceSurface|liveVoiceFailureSurface|captionRow|ConversationLiveVoiceCaptionLayout|ConversationLiveVoiceFailureLayout|ConversationLiveVoicePresentationFormatting|LiveVoiceCaptionAnnouncement|announceVoice" DesktopPet DesktopPetTests
```

Expected: no matches.

- [ ] **Step 11: Review and commit the unified presentation chunk**

Run:

```bash
git diff --check
git diff --stat
git diff -- DesktopPet/Conversation DesktopPetTests/ConversationComposerTests.swift DesktopPetTests/ConversationLiveVoiceControlsTests.swift DesktopPetTests/ConversationAccessibilityTests.swift DesktopPetTests/ConversationPanelTests.swift DesktopPetTests/DesktopPetMenuControllerTests.swift DesktopPetTests/PetSessionTests.swift
git add DesktopPet/Conversation/ConversationComposer.swift DesktopPet/Conversation/ConversationLiveVoiceControls.swift DesktopPet/Conversation/ConversationSurfaceView.swift DesktopPet/Conversation/ConversationPanelController.swift DesktopPet/Conversation/ConversationAccessibility.swift DesktopPetTests/ConversationComposerTests.swift DesktopPetTests/ConversationLiveVoiceControlsTests.swift DesktopPetTests/ConversationAccessibilityTests.swift DesktopPetTests/ConversationPanelTests.swift DesktopPetTests/DesktopPetMenuControllerTests.swift DesktopPetTests/PetSessionTests.swift
git commit -m "feat: unify text and voice conversation UI"
```

---

### Task 6: Verify the Privacy Boundary and Update Maintained Voice Documentation

**Files:**
- Modify: `DesktopPetTests/LiveVoiceIntegrationTests.swift:449-766`
- Modify: `docs/live-voice-architecture.md`
- Modify: `docs/live-voice-release-checklist.md`

**Interfaces:**
- Consumes: `ConversationSurfaceModel.consumeVoice(_:)` and the existing integration voice harness
- Produces: explicit test evidence that captions enter only the bounded UI projection while protocol secrets, raw errors, persistence, and text-request state remain isolated

- [ ] **Step 1: Split persistent projections from the bounded conversation projection**

Rename `desktopPetOwnedProjections(_:)` to
`persistentDesktopPetProjections(_:)` and keep these values in it:

```swift
return [
    fixture.session.composerText,
    fixture.session.responseText,
    String(describing: fixture.session.presentationState),
    String(describing: fixture.session.pendingRequests),
    String(describing: fixture.session.recentThreads),
    String(describing: fixture.session.lastError),
    String(describing: fixture.session.operationalError),
] + projectionData.compactMap {
    String(data: $0, encoding: .utf8)
}
```

Do not include `ConversationSurfaceModel.messages` in that helper; it is now
the explicitly allowed ephemeral caption presentation.

Rename the test to
`testVoiceCaptionsStayBoundedToConversationPresentationAndSecretsStayPrivate`.
After sending the user delta, move the assistant done notification below this
block so the user-only presentation is observed explicitly:

```swift
await fixture.eventually {
    fixture.session.liveVoice.presentation.userCaption != nil
}
let publishedUserCaption = try XCTUnwrap(
    fixture.session.liveVoice.presentation.userCaption
)
let publishedUserPrefix = String(
    publishedUserCaption.text.prefix(24)
)
let surface = ConversationSurfaceModel()
surface.consume(
    fixture.session.presentationState,
    responseText: { fixture.session.responseText }
)
surface.consumeVoice(fixture.session.liveVoice.presentation)
XCTAssertEqual(
    surface.voiceComposer.displayText,
    publishedUserCaption.text
)
XCTAssertEqual(fixture.session.composerText, "")
XCTAssertEqual(fixture.session.responseText, "")
```

Then send the existing `thread/realtime/transcript/done` assistant
notification, wait for its bounded presentation, and capture it:

```swift
try await fixture.notify(
    "thread/realtime/transcript/done",
    [
        "threadId": .string(fixture.threadID),
        "role": .string("assistant"),
        "text": .string(assistantCaptionSource),
    ]
)
await fixture.eventually {
    fixture.session.liveVoice.presentation.assistantCaption != nil
}
let publishedAssistantCaption = try XCTUnwrap(
    fixture.session.liveVoice.presentation.assistantCaption
)
let publishedAssistantPrefix = String(
    publishedAssistantCaption.text.prefix(24)
)
```

Retain the existing byte-bound assertions for both captions. After capturing
the assistant presentation, project it through the same surface:

```swift
surface.consumeVoice(fixture.session.liveVoice.presentation)
XCTAssertEqual(
    surface.messages.map(\.text),
    [publishedAssistantCaption.text]
)
XCTAssertEqual(surface.voiceComposer.displayText, "")
XCTAssertEqual(fixture.session.composerText, "")
XCTAssertEqual(fixture.session.responseText, "")
```

Split the prohibited values:

```swift
let persistentCaptionSecrets = [
    userCaptionSource,
    assistantCaptionSource,
    publishedUserPrefix,
    publishedAssistantPrefix,
]
let transportSecrets = [
    LiveVoiceIntegrationFixture.offerSDP,
    LiveVoiceIntegrationFixture.answerSDP,
    realtimeID,
    rawOAIEvent,
    outputAudio,
    "voice-private-error",
]
```

Assert both groups are absent from
`persistentDesktopPetProjections(fixture)`. Assert only `transportSecrets` are
absent from:

```swift
[
    surface.voiceComposer.displayText,
    String(describing: surface.messages),
    String(describing: surface.liveStatus),
]
```

After the failure event and teardown, call
`surface.consumeVoice(fixture.session.liveVoice.presentation)` and assert:

```swift
XCTAssertEqual(
    surface.voiceComposer.failureHint,
    "Live Voice ended. Continue typing or retry."
)
XCTAssertFalse(
    String(describing: surface.voiceComposer)
        .contains("voice-private-error")
)
XCTAssertEqual(
    surface.messages.map(\.text),
    [publishedAssistantCaption.text]
)
```

- [ ] **Step 2: Run the integration test and verify the boundary**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/LiveVoiceIntegrationTests/testVoiceCaptionsStayBoundedToConversationPresentationAndSecretsStayPrivate
```

Expected: PASS. A failure showing caption text in `PetSession` fields or a raw
transport value in the conversation projection is a release blocker.

- [ ] **Step 3: Update the maintained architecture document**

In `docs/live-voice-architecture.md`:

- Replace the separate caption-presentation language with the shared
  conversation projection.
- State that the composer is read-only during voice, user captions are
  UI-only, and assistant captions use the ordinary latest-reply bubble.
- State that Send/Start Voice become Microphone/Stop during an active call.
- State that the ordinary finalized-message tracker is the single assistant
  accessibility announcement owner; user speech is not echoed by a separate
  announcement path.
- Preserve the exact Codex `0.145.0` protocol, persistence warning, bounded
  captions, teardown, resource packaging, and dependency constraints.
- Change user-facing `End` wording to `Stop` without renaming protocol APIs.

In `docs/live-voice-release-checklist.md`, add manual checks:

```markdown
- [ ] Confirm user speech appears in the ordinary composer and assistant speech appears in the ordinary latest-reply bubble without role labels or voice-only formatting.
- [ ] Confirm the previous reply remains until new assistant text or voice content appears.
- [ ] While text is waiting and while voice is starting, listening, speaking, and stopping, click outside the character and confirm the interaction remains visible.
- [ ] Confirm voice failure restores editable text, shows only the generic in-composer hint, retains the last reply, and offers the correctly gated Retry Voice control.
```

- [ ] **Step 4: Run all focused native tests**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/ConversationAccessibilityTests \
  -only-testing:DesktopPetTests/ConversationComposerTests \
  -only-testing:DesktopPetTests/ConversationLiveVoiceControlsTests \
  -only-testing:DesktopPetTests/ConversationPanelTests \
  -only-testing:DesktopPetTests/ConversationProjectionTests \
  -only-testing:DesktopPetTests/ConversationSurfaceModelTests \
  -only-testing:DesktopPetTests/ConversationVoiceProjectionTests \
  -only-testing:DesktopPetTests/DesktopPetMenuControllerTests \
  -only-testing:DesktopPetTests/LiveVoiceCoordinatorTests \
  -only-testing:DesktopPetTests/LiveVoiceIntegrationTests \
  -only-testing:DesktopPetTests/PetSessionTests
```

Expected: PASS.

- [ ] **Step 5: Run the canonical repository gate**

Run:

```bash
./scripts/check
```

Expected:

- all Node voice tests pass;
- the complete Debug XCTest suite passes;
- Release build passes;
- Character tests, typecheck, production, and embedded checks pass.

Do not substitute a partial `xcodebuild` run for this gate.

- [ ] **Step 6: Perform the final scope and leak review**

Run:

```bash
git diff --check
git status --short
git diff --stat
rg -n "liveVoiceSurface|liveVoiceFailureSurface|captionRow|ConversationLiveVoiceCaptionLayout|ConversationLiveVoiceFailureLayout|ConversationLiveVoicePresentationFormatting|LiveVoiceCaptionAnnouncement|announceVoice" DesktopPet DesktopPetTests
rg -n "composerText = .*Caption|responseText = .*Caption|failure\\.message" DesktopPet/Conversation
```

Expected:

- no whitespace errors;
- only planned files changed;
- no removed voice-only presentation symbols remain;
- no caption-to-`PetSession` assignment exists;
- no raw `VoiceFailure.message` is rendered by conversation code.

Review the final diff against
`docs/superpowers/specs/2026-07-29-unified-conversation-surface-design.md`.
Confirm every new state branch is covered by a policy or projection test and
that no transport or persistence file changed.

- [ ] **Step 7: Commit the verified privacy and documentation chunk**

```bash
git add DesktopPetTests/LiveVoiceIntegrationTests.swift docs/live-voice-architecture.md docs/live-voice-release-checklist.md
git commit -m "test: verify unified voice presentation boundary"
```

- [ ] **Step 8: Record final evidence**

Run:

```bash
git status --short --branch
git log --oneline --decorate -8
```

Expected: clean worktree with six new implementation commits after this plan
commit. Record the focused test results and canonical gate totals in the final
handoff; do not claim hardware microphone or live-backend verification unless
it was actually performed.
