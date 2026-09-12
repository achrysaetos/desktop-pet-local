# Live Voice Architecture

Status: maintained architecture

## Goal

Provide live voice for the selected Codex thread through the exact Codex
0.145.0 V3 realtime protocol with the smallest maintainable implementation
that preserves the approved call, privacy, caption, accessibility, text-mode,
and teardown behavior.

The implementation uses an epoch-bound remote session, one session-owned
lifecycle, local-first teardown, and direct resource packaging. It does not
broaden the feature or address unrelated P2 work.

## Constraints

- Support only the exact stable Codex 0.145.0 V3 realtime protocol.
- Preserve ordinary text fallback whenever live voice is unavailable.
- Add no media, networking, state-machine, build, or testing dependency.
- Keep raw audio out of Desktop Pet native state and JSONL.
- Keep SDP, captions, realtime identifiers, and voice errors out of Desktop
  Pet persistence and logging. Bounded captions may exist only in the
  surface-owned, ephemeral conversation projection.
- Preserve the versioned first-use disclosure about stock Codex SQLite
  retention.
- Preserve Start Voice, Retry Voice, Microphone mute/unmute, Stop, captions,
  final-only accessibility announcements, status-menu control, and semantic
  character speaking projection.
- Preserve the existing exact-version probe and launch identity checks.
- Keep the current app-server FIFO writer and ordered event-delivery behavior
  in this pass.
- Keep startup-timeout, speaking-tail, optional-field compatibility,
  distribution signing, and other P2 work out of scope.

## Data Flow

1. `PetSession` authorizes Start for the selected thread after disclosure
   acceptance.
2. `VoiceWebViewHost` requests microphone access and creates a WebRTC offer.
3. `CodexAppServer.openRealtime` admits the exact V3 start write and returns a
   remote-session handle bound to that connection epoch and thread.
4. The coordinator waits for the start response, validates the started
   notification, applies the answer SDP, and waits for the peer connection.
5. The WebView runtime captures local audio, plays remote audio, discards data
   channel payloads, and exposes track mute.
6. Stop releases local media, orders the protocol Stop behind the admitted
   Start, observes a terminal close or deadline, and then disposes the peer and
   WebView.

No second app-server, thread model, transcript store, or native WebRTC
dependency is introduced.

## Shared Conversation Presentation

`ConversationSurfaceModel` owns the single ephemeral projection shown by the
conversation surface. During voice, the ordinary composer is read-only and
shows the bounded current user caption without copying it into
`PetSession.composerText`. Assistant captions use the ordinary latest-reply
bubble without role labels or voice-only formatting and never enter
`PetSession.responseText`. The projection retains one latest reply only; it
does not create history or persistence.

When voice is inactive, the unified composer exposes Send and Start Voice.
While voice is starting or active, those controls become Microphone and Stop.
Microphone preserves the existing mute/unmute behavior, and Stop invokes the
existing teardown path. A failure restores editable text and presents only the
generic in-composer hint; raw transport errors remain outside the conversation
projection.

The ordinary finalized-message tracker is the single owner of assistant
accessibility announcements for both text and voice replies. User speech is
displayed in the read-only composer and is not echoed through a separate
announcement path.

## Remote Admission Contract

`LiveVoiceRemoteServing` exposes one operation:

```swift
protocol LiveVoiceRemoteServing: Sendable {
    func openRealtime(
        threadID: String,
        offerSDP: String
    ) async throws -> any LiveVoiceRemoteSession
}
```

The returned handle exposes:

```swift
protocol LiveVoiceRemoteSession: Sendable {
    func waitUntilStarted() async throws
    func admitStop() async throws
}
```

`openRealtime` returns only after the Start write is admitted to the active
transport. The handle retains the Start request result, thread identifier, and
connection epoch. `waitUntilStarted` validates the empty Start response.
`admitStop` writes Stop only through the captured epoch and returns after that
write is admitted.

If the request deadline expires before writer admission is proven, the
app-server fences and shuts down that connection epoch. After writer admission,
the same deadline remains request-local and does not disconnect text traffic.

User Stop received while Start admission is suspended leaves a protocol-cleanup
task awaiting that admission without making terminal teardown wait past its
deadline. If Start is admitted later, exactly one matching Stop follows it.
If Start is proved unsent, no Stop is required. Cancellation never infers wire
ordering.

## Session Ownership

`LiveVoiceCoordinator` preserves its public API and
`LiveVoicePresentation`, but one main-actor `Session` owns:

- generation and selected thread identifier;
- disposable media host;
- remote admission task and epoch-bound handle;
- startup milestones;
- caption accumulators and speaking tail;
- pending mute operation;
- retained terminal and local-release failures;
- reset availability;
- one local-release task;
- one remote-settlement deadline; and
- one idempotent teardown task.

Remote ownership is an explicit phase:

```swift
enum RemotePhase {
    case none
    case admitting(Task<Result<any LiveVoiceRemoteSession, any Error>, Never>)
    case admitted(any LiveVoiceRemoteSession)
    case stopping(any LiveVoiceRemoteSession)
    case settled
    case uncertain
}
```

The phase becomes `stopping` synchronously before `admitStop` suspends.
Therefore a causally valid close notification cannot overtake the local stop
intent. The full settlement deadline is armed at that transition, before the
Stop write can suspend. Terminal uncertainty and its presentation are final,
but an already-created protocol-cleanup task may continue long enough to admit
one late matching Stop. It retains the epoch-bound wire obligation, not the
media host or WebView. An old handle cannot target a replacement app-server
connection.

The session replaces `StartupContext`, `RemoteTeardownContext`,
`HostTeardown`, generic task-owner tokens, three teardown barriers, and the
associated clearing helpers. Generation checks remain only at media and
app-server callback boundaries.

## Startup

The existing four remote/media milestones remain:

- accepted Start response;
- validated V3 started notification;
- applied answer SDP; and
- connected peer.

Capture start remains the trigger for the existing negotiation deadline. This
pass does not add an absolute pre-capture deadline because that is separate P2
policy work involving user-controlled macOS permission timing.

The call becomes listening only when all milestones are complete. Voice never
restarts automatically after failure, reconnect, wake, or selection change.

## Teardown

Teardown is idempotent and ordered:

1. Publish stopping, invalidate active callbacks, and cancel presentation-only
   work.
2. Call and await `stopLocalMedia`.
3. If Start admission is pending, let the protocol-cleanup task await it while
   the negotiation deadline continues to bound terminal teardown.
4. When Start admits, change remote phase to `stopping` and start the full
   remote-settlement deadline before awaiting `admitStop`.
5. Allow that one proof-bound Stop admission to finish after terminal
   uncertainty without reopening or downgrading the terminal presentation.
6. Treat `closed(requested)` and `closed(transport_closed)` as successful only
   after the owned stop intent is established.
7. Treat connection reset as settlement.
8. Treat deadline expiry as remote uncertainty requiring reconnect.
9. Close the peer transport and dispose the WebView.
10. Publish idle, retained failure, replacement availability, or
    reconnect-required failure and release the session.

Local-release failure forces WebView destruction but does not prevent the
matching remote Stop. A remote close received before owned stop intent remains
an abnormal terminal event and follows the existing reconnect fence.

The remote deadline begins after local release and stop intent, so WebKit
cleanup cannot consume its two-second budget. Deadline expiry releases and
disposes the media host even if Start or Stop admission remains suspended.

## Media Host

The existing split host operations remain:

- `stopLocalMedia()` releases tracks and verifies capture release;
- `closeTransport()` closes the peer/data channel with a bounded operation;
- `dispose()` removes handlers, navigation authority, and the WebView.

Native microphone shutdown requests `.none` directly through WebKit's
completion-handler API, so a suspended mutation does not retain the disposable
WebView past the cleanup deadline.

Cleanup continues to use the public `setMicrophoneCaptureState` API, a
nonpersistent data store, one-shot main-frame microphone permission, exact
content-world and document checks, structured SDP arguments, bounded bridge
messages, and forced destruction after local-release failure.

## Resource Packaging

Xcode copies exactly two canonical source files:

- `VoiceResources/Voice/voice.html`
- `VoiceResources/Voice/voice-runtime.mjs`

The app bundle contains exactly `Voice/voice.html` and
`Voice/voice-runtime.mjs`. The HTML loads the runtime as one classic external
local script:

```html
<script src="voice-runtime.mjs"></script>
```

The runtime contains no ESM export. It assigns `createVoiceRuntime` to
`globalThis`, installs `globalThis.desktopPetVoice` only when the page DOM and
WebKit bridge are present. Native bootstrap validates the complete adapter
synchronously after WebKit navigation finishes. Node tests use `await import(...)`
on this same canonical file and obtain
`createVoiceRuntime` from `globalThis`.

The HTML generator, page source module, committed generated copy workflow, and
mandatory Xcode Node phase are removed. Node remains a test dependency, not an
application-build dependency.

Resource validation retains:

- an exact two-file inventory;
- enumeration of all entries, including hidden entries;
- a real, non-symlink `Voice` directory;
- regular, non-symlink canonical child files;
- a restrictive static CSP;
- local-file-only navigation;
- production WebKit bootstrap coverage; and
- bundled-resource verification in the repository gate.

## Tests

Retained contract coverage includes:

- exact V3 request and notification mapping;
- Start-before-Stop admission under suspended and canceled work;
- connection-epoch isolation;
- both valid owned-stop close reasons;
- four startup milestones;
- local-release-before-remote-stop ordering;
- stop idempotence, deadline, reconnect, reset, and deinit behavior;
- disclosure before microphone access;
- bounded UI-only captions and one-owner final assistant accessibility
  announcements;
- unified composer/reply projection and Microphone/Stop presentation behavior;
- WebView permission, navigation, retention, and cleanup boundaries;
- exact static resource packaging and production bootstrap;
- text, delegation, approval, selection, lifecycle, and character continuity;
- one complete fake-server wire path; and
- the canonical Debug, Swift, Release, Node, Character, and bundle gate.

## Documentation

This document and `docs/live-voice-release-checklist.md` are the maintained
live-voice documentation.

The four superseded live-voice design and implementation-plan files under
`docs/superpowers/` are removed. Maintained plans and specifications remain
there as source documentation; disposable implementation logs and private
working notes are not packaged as product runtime resources.

## Acceptance Criteria

- Stop cannot reach the wire before its matching admitted Start.
- An owned normal Stop settles on either `requested` or `transport_closed`.
- Local microphone capture releases before remote Stop is admitted.
- The peer and WebView remain alive only until remote settlement or deadline.
- An old remote handle cannot affect a replacement connection.
- Disclosure, bounded UI-only captions, one-owner accessibility, unified
  controls, character projection, text fallback, delegated work, and approvals
  remain intact.
- The app build has no Node generation phase and bundles exactly two voice
  resources.
- No third-party dependency is added.
- The canonical repository gate passes.
- Production, resource, test, and documentation footprint is materially
  smaller without relaxing a retained contract.
