# Unified Voice Status Routing Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Keep the normal composer visually unchanged during live voice, show only recognized user speech or ordinary task status inside it, and prevent every voice-lifecycle status or duplicate thinking/working bubble from appearing.

**Architecture:** Remove lifecycle-status payloads from the pure voice projection so they cannot reach the UI. Keep ordinary task status in `ConversationSurfaceModel.liveStatus`, but add two derived presentation values: one selects the read-only voice composer's text with transcript-first precedence, and one suppresses the separate status bubble while voice is active. The SwiftUI view renders only those model decisions and retains its existing composer, reply, controls, layout, transport, and persistence boundaries.

**Tech Stack:** Swift 6, Combine, AppKit, SwiftUI, XCTest, command-line Xcode `xcodebuild`

## Global Constraints

- Never launch the Xcode GUI; command-line `xcodebuild` is allowed.
- Preserve the approved contract in `docs/superpowers/specs/2026-07-29-unified-conversation-surface-design.md`.
- Do not change realtime protocol, audio transport, backend, disclosure, teardown ownership, caption bounds, persistence, or diagnostics.
- Do not copy voice captions or task status into `PetSession.composerText` or `PetSession.responseText`.
- Keep the existing composer bubble, text view, assistant reply bubble, mirrored layout, controls, focus behavior, and accessibility ownership.
- Render no voice-lifecycle text for requesting permission, connecting, listening, muted, speaking, or stopping.
- While voice is active, composer display precedence is: nonempty user transcript, then ordinary task status, then empty text.
- While voice is active, ordinary task status must not also render in the replies section.
- When voice is inactive, ordinary text-mode status behavior must remain unchanged.
- Preserve the generic post-failure hint; it is an inactive-composer failure affordance, not a voice-lifecycle status.
- Add no dependency, timer, observer, persisted state, extra bubble, generalized transcript model, or view-tree inspection test.
- Follow red-green-refactor TDD and commit after every independently satisfactory task.

---

### Task 1: Make Voice Lifecycle Presentation Text-Free

**Files:**
- Modify: `DesktopPet/Conversation/ConversationVoiceProjection.swift`
- Test: `DesktopPetTests/ConversationVoiceProjectionTests.swift`
- Test: `DesktopPetTests/ConversationSurfaceModelTests.swift`

**Interfaces:**
- Consumes: `LiveVoicePresentation.state`, bounded user captions, and bounded assistant captions
- Produces: `ConversationVoiceComposerPresentation.voice(text:)` with transcript text only
- Preserves: `ConversationVoiceComposerPresentation.text(failureHint:)` for inactive text mode and generic failure recovery

- [ ] **Step 1: Add a failing lifecycle-state matrix test**

In `ConversationVoiceProjectionTests`, add:

```swift
func testVoiceLifecycleStatesNeverProduceComposerStatusText() {
    let states: [LiveVoiceState] = [
        .requestingPermission,
        .connecting,
        .listening(muted: false),
        .listening(muted: true),
        .speaking(muted: false),
        .speaking(muted: true),
        .stopping,
    ]

    for (offset, state) in states.enumerated() {
        var projection = ConversationVoiceProjection()

        XCTAssertNil(
            projection.consume(
                presentation(state),
                now: Date(
                    timeIntervalSinceReferenceDate:
                        60_000 + Double(offset)
                )
            )
        )
        XCTAssertEqual(
            projection.composer,
            .voice(text: ""),
            String(describing: state)
        )
    }
}
```

Update `testStoppingWithoutCaptionsClearsUserTranscriptUntilTerminalState` so
its stopping assertion is:

```swift
XCTAssertEqual(projection.composer, .voice(text: ""))
```

Update the existing expected values in this test file from
`.voice(text: ..., status: ...)` to `.voice(text: ...)`. Do not change the
generic failure-hint assertions.

- [ ] **Step 2: Run the focused test and verify RED**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/ConversationVoiceProjectionTests/testVoiceLifecycleStatesNeverProduceComposerStatusText \
  -only-testing:DesktopPetTests/ConversationVoiceProjectionTests/testStoppingWithoutCaptionsClearsUserTranscriptUntilTerminalState
```

Expected: compilation fails because `.voice` still requires `status:`, proving
the new public presentation shape is not implemented. If only old assertions
fail instead, confirm the matrix still observes the current lifecycle strings.

- [ ] **Step 3: Remove lifecycle status from the composer presentation type**

Change the enum to:

```swift
enum ConversationVoiceComposerPresentation: Equatable, Sendable {
    case text(failureHint: String?)
    case voice(text: String)

    var isVoiceActive: Bool {
        if case .voice = self { return true }
        return false
    }

    var displayText: String {
        guard case let .voice(text) = self else { return "" }
        return text
    }

    var failureHint: String? {
        guard case let .text(failureHint) = self else { return nil }
        return failureHint
    }
}
```

Mechanically update voice composer assignments:

```swift
composer = .voice(text: caption.text)
composer = .voice(text: "")
```

After handling changed user and assistant revisions, retain a nonempty user
transcript through non-speaking lifecycle updates, but clear it on stopping:

```swift
if presentation.assistantIsSpeaking {
    composer = .voice(text: "")
    return nil
}

if
    case .stopping = presentation.state,
    presentation.userCaption == nil
{
    composer = .voice(text: "")
} else if case let .voice(text) = composer, !text.isEmpty {
    composer = .voice(text: text)
} else {
    composer = .voice(text: "")
}
return nil
```

Delete `statusText(for:)` completely. Do not replace it with empty strings,
localized values, placeholders, or a second status enum.

- [ ] **Step 4: Update dependent model-test expectations**

In `ConversationSurfaceModelTests`, replace all values shaped like:

```swift
.voice(text: "Question", status: nil)
.voice(text: "", status: "Stopping Live Voice…")
```

with:

```swift
.voice(text: "Question")
.voice(text: "")
```

Retain the task-replacement assertions: stopping voice must remain active and
read-only across a task switch, but its displayed transcript must be empty
until the terminal voice state returns `.text(failureHint:)`.

- [ ] **Step 5: Run the focused projection and model suites**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/ConversationVoiceProjectionTests \
  -only-testing:DesktopPetTests/ConversationSurfaceModelTests
```

Expected: PASS. The alternating-turn, stable reply identity, task replacement,
partial finalization, and raw-failure privacy tests must remain green.

- [ ] **Step 6: Verify no voice lifecycle string remains in the presentation path**

Run:

```bash
rg -n "Requesting microphone permission|Connecting Live Voice|Listening…|Microphone muted|Stopping Live Voice" DesktopPet/Conversation DesktopPetTests/ConversationVoiceProjectionTests.swift DesktopPetTests/ConversationSurfaceModelTests.swift
rg -n "\.voice\\([^\\n]*status:|statusText\\(for:" DesktopPet/Conversation DesktopPetTests
git diff --check
```

Expected:

- the first search returns no conversation-presentation lifecycle string;
- the second search returns no obsolete `status:` associated value or
  `statusText(for:)`;
- no whitespace errors exist.

Strings used exclusively as menu-control help or lower-level state diagnostics
are outside this presentation change and must not be removed.

- [ ] **Step 7: Review and commit the text-free voice projection**

Run:

```bash
git diff -- DesktopPet/Conversation/ConversationVoiceProjection.swift DesktopPetTests/ConversationVoiceProjectionTests.swift DesktopPetTests/ConversationSurfaceModelTests.swift
git add DesktopPet/Conversation/ConversationVoiceProjection.swift DesktopPetTests/ConversationVoiceProjectionTests.swift DesktopPetTests/ConversationSurfaceModelTests.swift
git commit -m "fix: remove voice lifecycle status text"
```

---

### Task 2: Route Ordinary Task Status Through the Active Voice Composer

**Files:**
- Modify: `DesktopPet/Conversation/ConversationSurfaceModel.swift`
- Modify: `DesktopPet/Conversation/ConversationSurfaceView.swift`
- Test: `DesktopPetTests/ConversationSurfaceModelTests.swift`
- Modify: `docs/live-voice-release-checklist.md`

**Interfaces:**
- Consumes: `voiceComposer.displayText`, `voiceComposer.isVoiceActive`, and the existing `liveStatus`
- Produces: `voiceComposerDisplayText: String`
- Produces: `displayedLiveStatus: ConversationDisplayMessage?`
- View rule: the interaction section reads `voiceComposerDisplayText`; the replies section reads `displayedLiveStatus`

- [ ] **Step 1: Add failing status-placement and precedence tests**

Add this test to `ConversationSurfaceModelTests`:

```swift
func testActiveVoiceRoutesTaskStatusIntoComposerWithoutReplyStatus() {
    let scheduler = TestConversationScheduler(
        now: Date(timeIntervalSinceReferenceDate: 12_500)
    )
    let model = ConversationSurfaceModel(scheduler: scheduler)

    model.consume(
        presentation(
            health: .ready,
            turnID: nil,
            responseRevision: 0
        ),
        responseText: { "" }
    )
    model.activate()
    model.consumeVoice(
        LiveVoicePresentation(
            state: .listening(muted: false),
            userCaption: nil,
            assistantCaption: nil
        )
    )
    model.consume(
        presentation(
            health: .working,
            turnID: "voice-turn",
            responseRevision: 1
        ),
        responseText: { "" }
    )

    XCTAssertEqual(model.liveStatus?.text, "Thinking…")
    XCTAssertEqual(model.voiceComposerDisplayText, "Thinking…")
    XCTAssertNil(model.displayedLiveStatus)
}
```

Add a transcript-precedence and inactive-mode regression test:

```swift
func testVoiceTranscriptPrecedesTaskStatusAndTextModeKeepsStatusBubble() {
    let scheduler = TestConversationScheduler(
        now: Date(timeIntervalSinceReferenceDate: 12_600)
    )
    let model = ConversationSurfaceModel(scheduler: scheduler)

    model.consume(
        presentation(
            health: .ready,
            turnID: nil,
            responseRevision: 0
        ),
        responseText: { "" }
    )
    model.activate()
    model.consumeVoice(
        LiveVoicePresentation(
            state: .listening(muted: false),
            userCaption: LiveVoiceCaption(
                role: .user,
                text: "Recognized question",
                isFinal: false,
                wasTruncated: false,
                revision: 1
            ),
            assistantCaption: nil
        )
    )
    model.consume(
        presentation(
            health: .working,
            turnID: "voice-turn",
            responseRevision: 1
        ),
        responseText: { "" }
    )

    XCTAssertEqual(
        model.voiceComposerDisplayText,
        "Recognized question"
    )
    XCTAssertNil(model.displayedLiveStatus)

    model.consumeVoice(
        LiveVoicePresentation(
            state: .idle,
            userCaption: nil,
            assistantCaption: nil
        )
    )

    XCTAssertEqual(model.voiceComposerDisplayText, "")
    XCTAssertEqual(model.displayedLiveStatus?.text, "Thinking…")
}
```

These tests deliberately inspect pure model presentation values instead of
traversing SwiftUI/AppKit view hierarchies.

- [ ] **Step 2: Run the focused tests and verify RED**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/ConversationSurfaceModelTests/testActiveVoiceRoutesTaskStatusIntoComposerWithoutReplyStatus \
  -only-testing:DesktopPetTests/ConversationSurfaceModelTests/testVoiceTranscriptPrecedesTaskStatusAndTextModeKeepsStatusBubble
```

Expected: compilation fails because `voiceComposerDisplayText` and
`displayedLiveStatus` do not exist.

- [ ] **Step 3: Add the two derived presentation decisions to the model**

Add internal computed properties next to `voiceComposer`:

```swift
var voiceComposerDisplayText: String {
    let transcript = voiceComposer.displayText
    guard voiceComposer.isVoiceActive, transcript.isEmpty else {
        return transcript
    }
    return liveStatus?.text ?? ""
}

var displayedLiveStatus: ConversationDisplayMessage? {
    voiceComposer.isVoiceActive ? nil : liveStatus
}
```

Do not mutate or clear `liveStatus`. It remains the ordinary task-status source
and must become visible through the normal text-mode path when voice ends.
Do not publish a second property: both values are derived from existing
`@Published` state, so the observed model already invalidates the view when
either dependency changes.

- [ ] **Step 4: Wire the existing view to the model decisions**

In `ConversationSurfaceView.surfaceSection(.replies)`, change:

```swift
if model.state != .waiting, let liveStatus = model.liveStatus {
    thought(liveStatus)
}
```

to:

```swift
if
    model.state != .waiting,
    let liveStatus = model.displayedLiveStatus
{
    thought(liveStatus)
}
```

Change the read-only voice binding to:

```swift
private var voiceComposerText: Binding<String> {
    Binding(
        get: { model.voiceComposerDisplayText },
        set: { _ in }
    )
}
```

Update `hasBubbleContent` to use the value the replies section can actually
render:

```swift
private var hasBubbleContent: Bool {
    !model.messages.isEmpty
        || (model.displayedLiveStatus != nil && model.state != .waiting)
        || model.state == .composing
        || model.state == .waiting
}
```

Do not change the composer hierarchy, `ConversationComposerTextView`,
Microphone/Stop controls, `waiting` view, reply bubble, or section ordering.

- [ ] **Step 5: Run focused UI-model regressions**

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
  -only-testing:DesktopPetTests/ConversationPanelTests \
  -only-testing:DesktopPetTests/ConversationSurfaceModelTests \
  -only-testing:DesktopPetTests/ConversationVoiceProjectionTests
```

Expected: PASS. In particular:

- active voice with no transcript and no ordinary task status has an empty
  composer;
- active voice with ordinary task status shows that status through the
  composer display value and exposes no separate reply status;
- recognized speech takes precedence over ordinary task status;
- inactive text mode continues exposing ordinary status through the replies
  path;
- assistant content and voice controls remain unchanged.

- [ ] **Step 6: Strengthen the maintained manual release check**

In `docs/live-voice-release-checklist.md`, add immediately after the existing
shared composer/reply check:

```markdown
- [ ] During requesting permission, connecting, listening, mute/unmute, speaking, and stopping, confirm the ordinary composer shows no voice-lifecycle status text; before speech it is empty.
- [ ] While voice is active, trigger ordinary Thinking and Working states and confirm each appears inside the composer only once, never as an extra reply bubble; recognized user speech takes precedence.
```

- [ ] **Step 7: Review and commit the unified status routing**

Run:

```bash
git diff --check
git diff -- DesktopPet/Conversation/ConversationSurfaceModel.swift DesktopPet/Conversation/ConversationSurfaceView.swift DesktopPetTests/ConversationSurfaceModelTests.swift docs/live-voice-release-checklist.md
git add DesktopPet/Conversation/ConversationSurfaceModel.swift DesktopPet/Conversation/ConversationSurfaceView.swift DesktopPetTests/ConversationSurfaceModelTests.swift docs/live-voice-release-checklist.md
git commit -m "fix: route task status through voice composer"
```

---

### Task 3: Verify the Complete Correction

**Files:**
- Verify only; do not make opportunistic refactors

- [ ] **Step 1: Run all unified-conversation and voice integration tests**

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
  -only-testing:DesktopPetTests/LiveVoiceIntegrationTests \
  -only-testing:DesktopPetTests/PetSessionTests
```

Expected: PASS.

- [ ] **Step 2: Run the canonical repository gate**

Run:

```bash
./scripts/check
```

Expected:

- all Node voice tests pass;
- the complete Debug XCTest suite passes;
- the Release build passes;
- Character tests, typecheck, production, and embedded checks pass.

Do not substitute a partial `xcodebuild` run for this gate.

- [ ] **Step 3: Perform scope, string, and privacy review**

Run:

```bash
git diff --check HEAD~2
git status --short
git diff --stat HEAD~2
rg -n "Requesting microphone permission|Connecting Live Voice|Listening…|Microphone muted|Stopping Live Voice" DesktopPet/Conversation DesktopPetTests/ConversationVoiceProjectionTests.swift DesktopPetTests/ConversationSurfaceModelTests.swift
rg -n "\.voice\\([^\\n]*status:|statusText\\(for:" DesktopPet/Conversation DesktopPetTests
rg -n "composerText = .*Caption|responseText = .*Caption|failure\\.message" DesktopPet/Conversation
```

Expected:

- the worktree is clean and the last two commits contain only planned files;
- no lifecycle string or obsolete `status:` value remains in the conversation
  presentation path;
- no caption-to-`PetSession` assignment or raw failure rendering exists;
- no transport, persistence, panel-layout, or realtime state-machine file
  changed.

Review both implementation commits against
`docs/superpowers/specs/2026-07-29-unified-conversation-surface-design.md`.
Reject any new timer, observer, stored duplicate state, second bubble, special
voice formatting, or broad refactor.

- [ ] **Step 4: Record final evidence**

Run:

```bash
git status --short --branch
git log --oneline --decorate -6
```

Expected: clean worktree with the two implementation commits after this plan
commit. Record focused and canonical test totals in the final handoff. State
that hardware microphone, live backend, VoiceOver, and Instruments behavior
remain manual unless they were actually exercised.
