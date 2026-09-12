# Unified Text and Voice Conversation Surface Design

**Status:** Approved design
**Date:** 2026-07-29

## Summary

Use one conversation presentation for text and live voice. The existing
composer remains the user-input surface, the existing reply bubble remains the
assistant-output surface, and the controls change according to the active
interaction mode.

Submitting text no longer removes the previous reply while the next response is
only thinking or working. Focus loss no longer collapses an active submitted
turn or live voice session. Live voice no longer has separate caption, role,
failure, or response surfaces.

The implementation keeps live voice transport state isolated from
`PetSession`'s text request state. A small conversation-side projection adapts
voice captions for display without persisting them or making them eligible for
text submission.

## Goals

- Retain the previous assistant reply until the first content from the next
  assistant response replaces it.
- Keep thinking and working controls visible when focus moves outside the
  character.
- Preserve the existing idle-composer focus-loss behavior.
- Display live user speech in the existing composer.
- Display live assistant speech in the existing reply bubble.
- Replace Send and Start Voice with Microphone and Stop while voice is active.
- Keep the composer visually identical to text mode and never render
  voice-lifecycle status text such as requesting permission, connecting,
  listening, muted, or stopping.
- Preserve live voice mute, unmute, stop, retry, teardown, and transcript
  functionality.
- Remove parallel voice-specific presentation and formatting.
- Keep voice transcripts out of persisted and text-request state.
- Keep the state transition policy small, deterministic, and independently
  testable.

## Non-goals

- Changing the realtime voice protocol, audio transport, or backend.
- Persisting voice transcripts or adding voice history.
- Sending recognized voice text through the ordinary text request path.
- Adding a transcript list, speaker labels, timestamps, or voice-specific
  response styling.
- Changing the conversation panel's placement, mirrored section ordering,
  dimensions, or character interaction region.
- Changing explicit collapse, stop-turn, or voice-stop semantics.
- Retaining every old response; the surface still presents only the latest
  assistant reply.

## Current-system Findings

`ConversationSurfaceModel.refresh()` currently treats live status and visible
messages as mutually exclusive. When a submitted turn enters thinking or
working, it clears `messages`, so the prior assistant reply disappears before
new response content exists.

`ConversationPanelController.collapseFromFocusLoss()` collapses both composing
and waiting presentations. Collapsing a waiting presentation can convert the
surface to a passive reply and remove the active thinking or working control.

Live voice currently follows a second presentation path in
`ConversationSurfaceView`, supported by voice-specific caption, failure, role,
and control views. `LiveVoiceCoordinator` owns the realtime lifecycle and raw
caption accumulators, while `PetSession` separately owns the text composer and
response projection.

Keeping those data owners separate is useful: existing security boundaries
prevent voice transcripts and protocol details from entering persisted
conversation or text-request projections. The duplication is in presentation,
not transport ownership.

## Chosen Approach

Add one small conversation-side voice projection between
`LiveVoiceCoordinator` and `ConversationSurfaceModel`.

The projection exposes only the UI facts required by the shared conversation
surface:

- the current user utterance to display in the composer;
- the current assistant utterance to display as a normal
  `ConversationDisplayMessage`;
- whether the composer is in read-only voice mode;
- which unified composer controls are available.

`LiveVoiceCoordinator` remains the sole owner of realtime connection, audio,
mute, teardown, and raw caption accumulation. `PetSession` remains the sole
owner of editable text input, text submission, and ordinary response history.
The adapter does not copy voice captions into either `PetSession.composerText`
or `PetSession.responseText`.

`ConversationSurfaceModel` remains the single owner of what the surface
currently displays. It combines ordinary response projection with the bounded
voice presentation and applies one replacement rule for both modes.

`ConversationSurfaceView` renders one interaction section and one reply
section. The dedicated live-voice caption and failure surfaces, speaker labels,
and their layout helpers are removed. Existing mirrored above/below section
ordering continues to move the same shared sections.

## Reply Retention and Replacement

Live status and the last visible reply are no longer mutually exclusive.

For an ordinary text turn:

1. Submitting the composer starts thinking or working.
2. The existing assistant reply remains visible alongside that active status.
3. Status changes alone never clear the reply.
4. The first nonempty content from the new assistant response replaces the old
   reply.
5. Further deltas update that same new reply.

For a voice turn:

1. Starting voice leaves the existing assistant reply visible.
2. User speech updates only the shared composer's display projection.
3. The first nonempty assistant caption for the new voice turn replaces the old
   reply.
4. Further assistant deltas update the same normal reply.
5. A later user utterance updates the composer while the last assistant reply
   remains visible.

Empty captions, connection states, and status-only changes do not displace a
reply. Replacement occurs at the presentation boundary only when actual new
assistant content is available, avoiding timers, guessed completion windows,
and mode-specific edge-case rules.

## Focus and Collapse Policy

Focus loss collapses only an idle text composer.

It does not collapse:

- a submitted text turn that is thinking, working, or otherwise waiting;
- a starting, active, or stopping voice session;
- the active controls associated with either state.

Explicit collapse remains a separate action and keeps its existing semantics.
After a turn has finished, the normal passive-reply behavior is unchanged.
After voice ends, the composer returns to idle text mode and may once again
collapse through the existing idle focus-loss path.

## Unified Composer and Voice Flow

When voice is inactive, the existing composer remains editable and presents:

- Send;
- Start Voice.

When voice is starting or active, the same composer keeps its normal text-mode
appearance but becomes read-only. Recognized user speech is its input value.
Its controls become:

- Microphone, which toggles mute and unmute;
- Stop, which ends the voice session.

Controls may be temporarily disabled while connection or teardown work makes an
action invalid. Their identity and placement do not change, so mute and stop do
not create a separate control row or box.

Voice lifecycle is communicated only by the controls and their enabled state.
The composer does not render visible voice-specific status text for requesting
permission, connecting, listening, mute, or stopping. Before recognized speech
exists, its input area remains empty.

Ordinary task status remains mode-independent. If a voice-initiated task is
thinking or working, that ordinary status occupies the existing interaction
slot exactly as it does in text mode. It never appears as an additional reply
bubble beside the composer, and it does not create voice-specific styling.

Voice turn behavior is:

1. Start Voice keeps the shared composer in place and switches only its
   editability and controls.
2. Recognized user speech streams into the composer.
3. Ordinary thinking or working uses the same interaction presentation as a
   text turn.
4. When assistant speech begins, the composer clears.
5. Assistant speech streams into the ordinary reply bubble.
6. The next user utterance fills the composer while the assistant reply remains.
7. Stop ends voice, clears the composer display, retains the last assistant
   reply, and restores Send and Start Voice.

The voice projection tracks only enough turn identity to distinguish a new user
or assistant utterance from updates to the current one. It does not introduce a
general conversation history, duplicated session model, timer, or observer
graph.

## Failure Handling

A voice connection failure:

- stops the active voice presentation;
- returns the existing composer to editable text mode;
- retains the last assistant reply;
- makes the microphone action available to retry;
- presents a short generic failure hint as secondary text within that same
  composer bubble.

There is no dedicated voice failure bubble and raw transport errors are not
rendered as assistant responses. Detailed diagnostics remain in their existing
diagnostic channel rather than entering transcripts or user-visible response
content. Typing remains available while the generic hint is visible; editing or
retrying may dismiss it under the ordinary state transition.

## Accessibility

The shared controls expose state-specific labels for Start Voice, Mute,
Unmute, Stop Voice, and Retry Voice.

The composer identifies its read-only voice state and current transcript
without pretending that recognized speech is editable text. Assistant voice
content uses the ordinary reply accessibility path. The separate voice-caption
announcement path is removed so assistant captions are not announced twice.

Existing reduced-motion, focus, keyboard submission, and reply-scrolling
behavior remains unchanged.

## Privacy and Lifetime

Voice captions remain a bounded, UI-only in-memory projection.

They are not:

- persisted;
- copied into text request input or response fields;
- submitted through the text bridge;
- included in diagnostics;
- used as identifiers or protocol state.

Per-turn user display text clears when assistant output begins. Teardown clears
the user transcript and raw live presentation state. The final assistant
caption may remain only as the latest visible reply, matching the user's
explicit retention requirement. Reconnecting or starting a later turn replaces
it under the same content-driven rule as text.

The shared composer and reply render caption text exactly as ordinary text.
Voice-specific role labels and visible truncation annotations are not appended.

Existing protections for SDP, realtime identifiers, raw audio, and transport
errors remain intact. Security tests are adjusted only to allow the bounded
conversation presentation to contain the user-visible captions it must render.

## Testing

Implementation follows test-driven development with focused deterministic
tests before view integration.

Model and projection tests cover:

1. Thinking or working retains the prior text reply.
2. Status-only changes do not displace a reply.
3. The first new text response content replaces the prior reply.
4. Voice startup and user captions retain the prior reply.
5. User captions appear in the composer projection and never mutate
   `PetSession` text fields.
6. The first assistant voice content clears the user projection and replaces
   the prior reply.
7. Later voice deltas update the same reply.
8. A new user utterance changes the composer while retaining the last assistant
   reply.
9. Voice stop clears user input and retains the final assistant reply.
10. Voice failure restores editable text mode, exposes retry, and retains the
    reply without rendering raw errors.

Controller and control-policy tests cover:

1. Focus loss collapses an idle composer.
2. Focus loss does not collapse a waiting text turn.
3. Focus loss does not hide starting, active, or stopping voice.
4. Idle mode exposes Send and Start Voice.
5. Active voice exposes Microphone and Stop.
6. Microphone toggles mute and unmute.
7. Transitional states disable only invalid controls.
8. Voice lifecycle states never produce visible status text in the composer.
9. Thinking and working use the normal interaction surface during voice and
   never render as an additional reply bubble.

Accessibility and security tests cover:

1. Assistant voice output has one announcement owner.
2. Voice controls expose accurate labels for their current actions.
3. User-visible captions exist only in the bounded presentation projection.
4. Voice captions never become text submissions or persisted session content.
5. Transport secrets and raw errors remain excluded from every desktop-pet
   projection.

The full automated suite verifies text conversation, live voice transport,
panel placement, mirrored layout, attention handling, and character behavior.
Manual verification exercises text and voice above and below the character,
focus changes, multiple voice turns, mute/unmute, stopping, and connection
failure.

## Alternatives Rejected

### Copy Voice Captions into `PetSession`

Reusing `composerText` and `responseText` directly would reduce view plumbing,
but it would mix voice presentation with editable request state, risk accidental
text submission or persistence, and weaken the existing security boundary.

### Restyle the Dedicated Voice Surface

Making the voice-only caption surface resemble the ordinary composer and reply
would preserve two state and layout paths. It would not satisfy genuine reuse
and would leave future behavior fixes duplicated.

### Introduce a Unified Persisted Conversation Model

A general text-and-voice transcript store would be substantially broader than
the requested latest-reply behavior. It would add retention and privacy
decisions without functional benefit here.

### Clear Replies on Submission

The current mutually exclusive status/reply behavior is simple, but it creates
unnecessary blanking and loses useful context before replacement content
exists. Retaining one prior reply costs no additional history model.
