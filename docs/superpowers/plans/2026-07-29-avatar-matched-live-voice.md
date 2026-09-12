# Avatar-Matched Live Voice Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Send Maple for female-avatar Live Voice sessions and Cove for male-avatar sessions while keeping an active session's captured voice unchanged.

**Architecture:** Represent the two intentional personas as a typed native enum. `CharacterCoordinator` derives the preferred persona from the persisted/current avatar and configures `LiveVoiceCoordinator`; each internal voice session snapshots that preference and passes it through the remote-serving protocol to the exact `thread/realtime/start.voice` field.

**Tech Stack:** Swift 6, AppKit/SwiftUI, XCTest, Codex 0.145.0 experimental app-server JSON-RPC, WebRTC through the existing isolated WKWebView host.

## Global Constraints

- Female avatar maps exactly to `maple`; male avatar maps exactly to `cove`.
- A voice is captured once when Live Voice starts and never changes during that session.
- An avatar change during an active session affects only the next session.
- Do not add a voice picker, dynamic voice discovery, or a separately persisted voice preference.
- Do not change the realtime prompt, model, output modality, protocol version, WebRTC transport, or transcript-tail policy.
- Do not silently omit or substitute the requested persona after a realtime-start failure.
- Preserve the exact Codex 0.145.0 Live Voice version gate and the existing text-only fallback.
- Add no external dependency and do not restructure unrelated voice, session, character, or UI code.
- Follow red-green-refactor for every production behavior change and run the complete `./scripts/check` gate before completion.

---

## File Map

- `DesktopPet/Voice/LiveVoiceModels.swift`: define the two app-supported wire personas and extend the remote-serving interface in Task 3.
- `DesktopPet/Protocol/CodexRequestFactory.swift`: encode the required persona into `thread/realtime/start`.
- `DesktopPet/Bridge/CodexAppServer.swift`: forward the captured persona to the request factory.
- `DesktopPet/Character/CharacterVoicePersona.swift`: contain the sole avatar-to-persona mapping.
- `DesktopPet/Character/CharacterCoordinator.swift`: synchronize the loaded/current avatar into the voice coordinator.
- `DesktopPet/Voice/LiveVoiceCoordinator.swift`: own the preferred persona and snapshot it into each internal session.
- `DesktopPetTests/CodexRequestFactoryTests.swift`: verify exact wire values and unchanged request fields.
- `DesktopPetTests/CharacterVoicePersonaTests.swift`: verify the complete two-avatar mapping.
- `DesktopPetTests/CharacterPanelTests.swift`: verify launch and avatar-menu synchronization.
- `DesktopPetTests/LiveVoiceCoordinatorTests.swift`: verify active-session capture and next-session behavior.
- `DesktopPetTests/PetSessionTests.swift`: verify the persona crosses the normal `PetSession` start path.
- `DesktopPetTests/AttentionPanelTests.swift`, `DesktopPetTests/ConversationPanelTests.swift`: update test service conformances for the typed remote interface.
- `README.md`: document avatar-matched session behavior.

### Task 1: Encode an Explicit Realtime Voice

**Files:**
- Modify: `DesktopPet/Voice/LiveVoiceModels.swift:1-17`
- Modify: `DesktopPet/Protocol/CodexRequestFactory.swift:24-42`
- Modify: `DesktopPet/Bridge/CodexAppServer.swift:269-289`
- Test: `DesktopPetTests/CodexRequestFactoryTests.swift:38-94`

**Interfaces:**
- Consumes: existing `JSONValue`, `RealtimeLimits`, and `RealtimeRequestError`.
- Produces: `enum LiveVoicePersona: String, Equatable, Sendable { case cove; case maple }`.
- Produces: `CodexRequestFactory.startRealtimeParams(threadID:offerSDP:voice:)`.
- Leaves `CodexAppServer.openRealtime` temporarily selecting `.cove`; Task 3 replaces that local constant with the captured session value.

- [ ] **Step 1: Write the failing wire-format test**

Add this focused test to `CodexRequestFactoryTests`:

```swift
func testRealtimeStartIncludesExactRequestedVoice() throws {
    for (voice, rawValue) in [
        (LiveVoicePersona.cove, "cove"),
        (LiveVoicePersona.maple, "maple"),
    ] {
        let params = try CodexRequestFactory.startRealtimeParams(
            threadID: "thread-1",
            offerSDP: "v=0\r\n",
            voice: voice
        )

        XCTAssertEqual(params["voice"], .string(rawValue))
    }
}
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
  -only-testing:DesktopPetTests/CodexRequestFactoryTests/testRealtimeStartIncludesExactRequestedVoice
```

Expected: compilation fails because `LiveVoicePersona` and the `voice`
parameter do not exist. This is the feature-missing failure.

- [ ] **Step 3: Add the minimal typed persona**

Add near the top of `LiveVoiceModels.swift`:

```swift
enum LiveVoicePersona: String, Equatable, Sendable {
    case cove
    case maple
}
```

- [ ] **Step 4: Require and encode the persona**

Change the request-factory signature and object construction to:

```swift
static func startRealtimeParams(
    threadID: String,
    offerSDP: String,
    voice: LiveVoicePersona
) throws -> JSONValue {
    guard RealtimeLimits.isWithin(offerSDP, byteLimit: RealtimeLimits.sdpBytes) else {
        throw RealtimeRequestError.offerSDPTooLarge(
            maximumBytes: RealtimeLimits.sdpBytes
        )
    }
    return .object([
        "threadId": .string(threadID),
        "version": .string("v3"),
        "outputModality": .string("audio"),
        "voice": .string(voice.rawValue),
        "transport": .object([
            "type": .string("webrtc"),
            "sdp": .string(offerSDP),
        ]),
    ])
}
```

- [ ] **Step 5: Update existing request-factory tests**

Pass `voice: .cove` in the existing exact-body and SDP-boundary calls. Add
`"voice": .string("cove")` to the expected exact body and remove `"voice"`
from the list of fields expected to be absent. Do not change any other
expected field.

- [ ] **Step 6: Keep the production caller buildable**

Update the existing `CodexAppServer.openRealtime` request-factory call:

```swift
params: try CodexRequestFactory.startRealtimeParams(
    threadID: threadID,
    offerSDP: offerSDP,
    voice: .cove
),
```

This makes the wire choice explicit while preserving the current effective
behavior until Task 3 carries the avatar-derived value end to end.

- [ ] **Step 7: Run the request-factory suite and verify GREEN**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/CodexRequestFactoryTests
```

Expected: all `CodexRequestFactoryTests` pass, including Cove, Maple, and both
SDP byte-boundary cases.

- [ ] **Step 8: Commit the explicit wire support**

```bash
git add \
  DesktopPet/Voice/LiveVoiceModels.swift \
  DesktopPet/Protocol/CodexRequestFactory.swift \
  DesktopPet/Bridge/CodexAppServer.swift \
  DesktopPetTests/CodexRequestFactoryTests.swift
git commit -m "feat: encode explicit live voice persona"
```

### Task 2: Map Avatars to the Preferred Persona

**Files:**
- Create: `DesktopPet/Character/CharacterVoicePersona.swift`
- Create: `DesktopPetTests/CharacterVoicePersonaTests.swift`
- Modify: `DesktopPet/Voice/LiveVoiceCoordinator.swift:172-215,325-375`
- Modify: `DesktopPet/Character/CharacterCoordinator.swift:125-149,696-701`
- Modify: `DesktopPetTests/CharacterPanelTests.swift:1-45,239-337`

**Interfaces:**
- Consumes: `CharacterAvatar` and `LiveVoicePersona` from Task 1.
- Produces: `CharacterAvatar.liveVoicePersona: LiveVoicePersona`.
- Produces: `LiveVoiceCoordinator.preferredPersona` with an internal getter and private setter.
- Produces: `LiveVoiceCoordinator.setPreferredPersona(_:)`.
- Does not yet change the remote-serving signature; Task 3 snapshots and transmits this preference.

- [ ] **Step 1: Write the failing complete-mapping test**

Create `DesktopPetTests/CharacterVoicePersonaTests.swift`:

```swift
import XCTest
@testable import DesktopPet

final class CharacterVoicePersonaTests: XCTestCase {
    func testEveryAvatarMapsToItsMatchingVoicePersona() {
        XCTAssertEqual(CharacterAvatar.female.liveVoicePersona, .maple)
        XCTAssertEqual(CharacterAvatar.male.liveVoicePersona, .cove)
        XCTAssertEqual(CharacterAvatar.allCases.count, 2)
    }
}
```

- [ ] **Step 2: Run the mapping test and verify RED**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/CharacterVoicePersonaTests
```

Expected: compilation fails because `CharacterAvatar.liveVoicePersona` is
missing.

- [ ] **Step 3: Implement the exhaustive mapping**

Create `DesktopPet/Character/CharacterVoicePersona.swift`:

```swift
import Foundation

extension CharacterAvatar {
    var liveVoicePersona: LiveVoicePersona {
        switch self {
        case .female:
            .maple
        case .male:
            .cove
        }
    }
}
```

- [ ] **Step 4: Run the mapping test and verify GREEN**

Run the command from Step 2 again.

Expected: `CharacterVoicePersonaTests` passes.

- [ ] **Step 5: Write the failing coordinator-synchronization test**

Add to `CharacterPanelTests`:

```swift
func testCoordinatorSynchronizesVoicePersonaAtLaunchAndAvatarSelection() throws {
    let fixture = CharacterPanelCoordinatorFixture(avatar: .male)
    defer { fixture.dispose() }

    XCTAssertEqual(fixture.voice.preferredPersona, .cove)

    let rootMenu = try statusMenu(of: fixture.coordinator)
    rootMenu.delegate?.menuNeedsUpdate?(rootMenu)
    let characterMenu = try XCTUnwrap(
        rootMenu.items.first { $0.title == "Character" }?.submenu
    )
    let avatarMenu = try XCTUnwrap(
        characterMenu.items.first { $0.title == "Avatar" }?.submenu
    )
    let femaleIndex = try XCTUnwrap(
        avatarMenu.items.firstIndex { $0.title == "Female" }
    )

    avatarMenu.performActionForItem(at: femaleIndex)

    XCTAssertEqual(fixture.voice.preferredPersona, .maple)
}
```

Change the fixture and preference store to accept a starting avatar:

```swift
init(avatar: CharacterAvatar = .female) {
    let recorder = recorder
    voice = LiveVoiceCoordinator(
        hostFactory: { generation, mount, eventHandler in
            let host = CharacterPanelVoiceHost(
                generation: generation,
                mount: mount,
                eventHandler: eventHandler
            )
            recorder.hosts.append(host)
            return host
        }
    )
    voice.connectionDidReset(availability: .available)
    session = PetSession(
        serviceFactory: { fatalError("Unused service factory") },
        preferencesStore: CharacterPanelPetPreferencesStore(),
        liveVoice: voice
    )
    attentionPanelController = AttentionPanelController(session: session)
    coordinator = CharacterCoordinator(
        session: session,
        attentionPanelController: attentionPanelController,
        preferencesStore: CharacterPanelPreferencesStore(avatar: avatar),
        legacyPositionStore: CharacterPanelLegacyPositionStore(),
        bundle: Bundle(for: CharacterPanelTests.self)
    )
}
```

```swift
private final class CharacterPanelPreferencesStore: CharacterPreferencesStoring {
    private let preferences: CharacterPreferences

    init(avatar: CharacterAvatar = .female) {
        preferences = CharacterPreferences(avatar: avatar)
    }

    func load() -> CharacterPreferences {
        preferences
    }

    func save(_: CharacterPreferences) -> Bool {
        true
    }
}
```

- [ ] **Step 6: Run the coordinator test and verify RED**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/CharacterPanelTests/testCoordinatorSynchronizesVoicePersonaAtLaunchAndAvatarSelection
```

Expected: compilation fails because `preferredPersona` and
`setPreferredPersona` do not exist.

- [ ] **Step 7: Add the preferred-persona state**

Add to `LiveVoiceCoordinator`:

```swift
private(set) var preferredPersona: LiveVoicePersona
```

Add an initializer parameter after `hostFactory`:

```swift
preferredPersona: LiveVoicePersona = .cove,
```

Assign it before constructing the initial presentation:

```swift
self.preferredPersona = preferredPersona
```

Add this main-actor method:

```swift
func setPreferredPersona(_ persona: LiveVoicePersona) {
    preferredPersona = persona
}
```

The property is intentionally not `@Published`; it has no direct UI and takes
effect only when a new session starts.

- [ ] **Step 8: Synchronize character state into voice state**

In `CharacterCoordinator.init`, after `super.init()` and before
`configureShell()`:

```swift
session.liveVoice.setPreferredPersona(preferences.avatar.liveVoicePersona)
```

In `selectAvatar`, update the preferred persona immediately after changing the
in-memory avatar:

```swift
private func selectAvatar(_ avatar: CharacterAvatar) {
    guard preferences.avatar != avatar else { return }
    preferences.avatar = avatar
    session.liveVoice.setPreferredPersona(avatar.liveVoicePersona)
    persistPreferences()
    publishCurrentState()
}
```

- [ ] **Step 9: Run focused character tests and verify GREEN**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/CharacterVoicePersonaTests \
  -only-testing:DesktopPetTests/CharacterPanelTests
```

Expected: both suites pass. Existing media mount, menu, sleep, and renderer
replacement tests remain green.

- [ ] **Step 10: Commit avatar preference synchronization**

```bash
git add \
  DesktopPet/Character/CharacterVoicePersona.swift \
  DesktopPet/Character/CharacterCoordinator.swift \
  DesktopPet/Voice/LiveVoiceCoordinator.swift \
  DesktopPetTests/CharacterVoicePersonaTests.swift \
  DesktopPetTests/CharacterPanelTests.swift
git commit -m "feat: map avatars to live voice personas"
```

### Task 3: Capture and Propagate the Persona Per Session

**Files:**
- Modify: `DesktopPet/Voice/LiveVoiceModels.swift:118-124`
- Modify: `DesktopPet/Voice/LiveVoiceCoordinator.swift:24-164,325-375,840-870`
- Modify: `DesktopPet/Bridge/CodexAppServer.swift:269-289`
- Modify: `DesktopPetTests/LiveVoiceCoordinatorTests.swift:35-165,2695-2735`
- Modify: `DesktopPetTests/PetSessionTests.swift:360-405,3879-3910,4197-4207`
- Modify: `DesktopPetTests/AttentionPanelTests.swift:361-367`
- Modify: `DesktopPetTests/ConversationPanelTests.swift:1245-1251`
- Modify: `DesktopPetTests/CharacterPanelTests.swift:335-341`

**Interfaces:**
- Consumes: `LiveVoiceCoordinator.preferredPersona` and
  `LiveVoicePersona` from Tasks 1-2.
- Changes: `LiveVoiceRemoteServing.openRealtime(threadID:offerSDP:voice:)`.
- Produces: internal `LiveVoiceCoordinator.Session.voice`, captured before
  asynchronous offer generation.
- Produces: exact avatar-derived `voice` propagation from coordinator session
  through `CodexAppServer` to the Task 1 request factory.

- [ ] **Step 1: Write the failing session-capture test**

Add to `LiveVoiceCoordinatorTests`:

```swift
func testPersonaChangeAfterStartAppliesOnlyToTheNextSession() async {
    let harness = VoiceCoordinatorHarness()
    harness.coordinator.setPreferredPersona(.maple)

    XCTAssertTrue(
        harness.coordinator.start(
            threadID: "thread-1",
            remote: harness.remote
        )
    )
    harness.coordinator.setPreferredPersona(.cove)

    let firstHost = harness.hosts[0]
    await eventually { firstHost.requestOfferCount == 1 }
    firstHost.resolveOffer(.success("first-offer"))
    await eventually { harness.remote.startRequests.count == 1 }
    XCTAssertEqual(harness.remote.startRequests[0].voice, .maple)

    harness.remote.resolveStart(.failure(.invalidStartResponse))
    await eventually { firstHost.stopLocalMediaCount == 1 }
    firstHost.resolveLocalStop(.success(()))
    await eventually {
        if case .failed = harness.coordinator.state { return true }
        return false
    }

    XCTAssertTrue(
        harness.coordinator.start(
            threadID: "thread-1",
            remote: harness.remote
        )
    )
    let secondHost = harness.hosts[1]
    await eventually { secondHost.requestOfferCount == 1 }
    secondHost.resolveOffer(.success("second-offer"))
    await eventually { harness.remote.startRequests.count == 2 }
    XCTAssertEqual(harness.remote.startRequests[1].voice, .cove)

    harness.remote.resolveStart(.failure(.invalidStartResponse))
    await eventually { secondHost.stopLocalMediaCount == 1 }
    secondHost.resolveLocalStop(.success(()))
    await eventually {
        if case .failed = harness.coordinator.state { return true }
        return false
    }
}
```

Extend `FakeLiveVoiceRemote.startRequests` in the test to record:

```swift
private(set) var startRequests:
    [(threadID: String, offerSDP: String, voice: LiveVoicePersona)] = []
```

- [ ] **Step 2: Add the failing normal-session propagation assertion**

In `PetSessionTests.testRealtimeRoutingReturnsBeforeHostAndRemoteContinuations`,
after waiting for the first realtime request, assert the normal app path:

```swift
let realtimeStartRequests = await service.realtimeStartRequests
XCTAssertEqual(realtimeStartRequests.first?.voice, .cove)
```

Extend `FakeCodexService.RealtimeStartRequest`:

```swift
struct RealtimeStartRequest: Sendable, Equatable {
    let threadID: String
    let offerSDP: String
    let voice: LiveVoicePersona
}
```

- [ ] **Step 3: Run both focused tests and verify RED**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/LiveVoiceCoordinatorTests/testPersonaChangeAfterStartAppliesOnlyToTheNextSession \
  -only-testing:DesktopPetTests/PetSessionTests/testRealtimeRoutingReturnsBeforeHostAndRemoteContinuations
```

Expected: compilation fails because the remote-serving interface and recorded
requests do not yet carry `voice`.

- [ ] **Step 4: Extend the typed remote-serving interface**

Change `LiveVoiceRemoteServing` to:

```swift
protocol LiveVoiceRemoteServing: Sendable {
    func openRealtime(
        threadID: String,
        offerSDP: String,
        voice: LiveVoicePersona
    ) async throws -> any LiveVoiceRemoteSession
}
```

- [ ] **Step 5: Capture the persona in the internal session**

Add the immutable field:

```swift
let voice: LiveVoicePersona
```

Change the internal session initializer to accept and assign it:

```swift
init(
    generation: UInt64,
    threadID: String,
    voice: LiveVoicePersona,
    remote: any LiveVoiceRemoteServing,
    host: any VoiceMediaHosting
) {
    self.generation = generation
    self.threadID = threadID
    self.voice = voice
    self.remote = remote
    self.host = host
}
```

When `LiveVoiceCoordinator.start` constructs a session, snapshot the preference:

```swift
let createdSession = Session(
    generation: acceptedGeneration,
    threadID: threadID,
    voice: preferredPersona,
    remote: remote,
    host: createdHost
)
```

When offer creation succeeds, forward only the captured field:

```swift
let admitted = try await session.remote.openRealtime(
    threadID: session.threadID,
    offerSDP: offerSDP,
    voice: session.voice
)
```

Do not read `preferredPersona` inside the asynchronous startup task.

- [ ] **Step 6: Forward the persona through CodexAppServer**

Change the method signature:

```swift
func openRealtime(
    threadID: String,
    offerSDP: String,
    voice: LiveVoicePersona
) async throws -> any LiveVoiceRemoteSession {
```

Replace the Task 1 `.cove` constant with:

```swift
params: try CodexRequestFactory.startRealtimeParams(
    threadID: threadID,
    offerSDP: offerSDP,
    voice: voice
),
```

- [ ] **Step 7: Update all test conformances and recorders**

Add `voice _: LiveVoicePersona` to the unused stub implementations in:

- `DesktopPetTests/AttentionPanelTests.swift`
- `DesktopPetTests/ConversationPanelTests.swift`
- `DesktopPetTests/CharacterPanelTests.swift`

Change `FakeLiveVoiceRemote.openRealtime` in
`LiveVoiceCoordinatorTests.swift` to:

```swift
func openRealtime(
    threadID: String,
    offerSDP: String,
    voice: LiveVoicePersona
) async throws -> any LiveVoiceRemoteSession {
    recordEffect?(.remoteStart)
    startRequests.append((threadID, offerSDP, voice))
    session.bind(threadID: threadID)
    return try await withCheckedThrowingContinuation {
        admissionContinuation = $0
    }
}
```

Change `FakeCodexService.openRealtime` in `PetSessionTests.swift` to:

```swift
func openRealtime(
    threadID: String,
    offerSDP: String,
    voice: LiveVoicePersona
) async throws -> any LiveVoiceRemoteSession {
    await actionLog?.record("remote.start")
    realtimeStartRequests.append(
        RealtimeStartRequest(
            threadID: threadID,
            offerSDP: offerSDP,
            voice: voice
        )
    )
    return RemoteSession(service: self, threadID: threadID)
}
```

Use `rg -n 'func openRealtime\\(' DesktopPet DesktopPetTests` and confirm every
result has the same three-argument signature.

- [ ] **Step 8: Run the focused session tests and verify GREEN**

Run the command from Step 3 again.

Expected: both tests pass. The first request remains Maple after the preference
changes, the second request uses Cove, and the normal PetSession path records
Cove.

- [ ] **Step 9: Run the complete native XCTest suite**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  CODE_SIGNING_ALLOWED=NO
```

Expected: every `DesktopPetTests` test passes. No service conformance or
call-site compiler failures remain.

- [ ] **Step 10: Commit end-to-end persona propagation**

```bash
git add \
  DesktopPet/Voice/LiveVoiceModels.swift \
  DesktopPet/Voice/LiveVoiceCoordinator.swift \
  DesktopPet/Bridge/CodexAppServer.swift \
  DesktopPetTests/LiveVoiceCoordinatorTests.swift \
  DesktopPetTests/PetSessionTests.swift \
  DesktopPetTests/AttentionPanelTests.swift \
  DesktopPetTests/ConversationPanelTests.swift \
  DesktopPetTests/CharacterPanelTests.swift
git commit -m "feat: match live voice to active avatar"
```

### Task 4: Document and Verify the Complete Change

**Files:**
- Modify: `README.md:94-102`

**Interfaces:**
- Consumes: the completed avatar-to-persona and per-session capture behavior.
- Produces: user-facing documentation for launch, avatar changes, and active
  session stability.

- [ ] **Step 1: Update the Live Voice documentation**

Add this paragraph after the first paragraph under `## Experimental live voice`:

```markdown
Each new Live Voice session matches the current character avatar: Female uses
Maple and Male uses Cove. Changing the avatar during an active session leaves
that session's voice unchanged and applies the newly matched voice the next
time Live Voice starts.
```

- [ ] **Step 2: Run documentation and diff checks**

Run:

```bash
git diff --check
rg -n 'Maple|Cove|active session' README.md
```

Expected: `git diff --check` prints nothing, and `rg` prints the new paragraph.

- [ ] **Step 3: Run the complete repository verification gate**

Run:

```bash
./scripts/check
```

Expected: the Node voice tests, complete Swift XCTest suite, Release macOS
build, TypeScript checks, Vitest suite, motion validation, production bundle
verification, and byte-identical embedded build verification all exit
successfully.

- [ ] **Step 4: Inspect the final scope**

Run:

```bash
git status --short
git diff --stat origin/master...HEAD
git diff origin/master...HEAD -- \
  DesktopPet \
  DesktopPetTests \
  README.md
```

Expected: the branch-wide stat contains the design, plan, and planned
implementation files. The scoped diff contains only the planned voice,
character mapping, tests, and README changes. No generated `DerivedData`,
character bundle, asset, project, or dependency files appear.

- [ ] **Step 5: Commit documentation**

```bash
git add README.md
git commit -m "docs: explain avatar-matched live voice"
```

- [ ] **Step 6: Perform completion verification**

Invoke `superpowers:verification-before-completion`, confirm the latest
`./scripts/check` evidence is from the current committed tree, and verify:

```bash
git status --short --branch
git log -6 --oneline --decorate
```

Expected: the worktree is clean; the design, plan, wire support, mapping,
end-to-end behavior, and documentation commits are present.
