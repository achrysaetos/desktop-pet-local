# Avatar-Matched Live Voice Design

## Status

Approved for implementation on 2026-07-29.

## Summary

Desktop Pet will explicitly select the Live Voice persona that matches the
current character avatar:

- Female avatar: `maple`
- Male avatar: `cove`

The selected persona is captured when a Live Voice session starts. Changing the
avatar during an active session does not interrupt or alter that session; the
new persona applies to the next voice session.

## Context

The app currently omits the optional `voice` field from
`thread/realtime/start`, so Codex chooses its default voice. The installed,
supported Codex 0.145.0 experimental schema defines a typed `voice` field and
includes both `cove` and `maple`.

Character avatar preference is loaded and changed by `CharacterCoordinator`.
Voice lifecycle and session ownership belong to `LiveVoiceCoordinator`.
`PetSession` starts voice but should not become a second owner of
character-derived preference state.

## Goals

- Use Maple for every newly started female-avatar voice session.
- Use Cove for every newly started male-avatar voice session.
- Keep the voice fixed for the lifetime of an active session.
- Preserve the existing voice start, failure, retry, mute, and teardown
  behavior.
- Represent supported personas as typed native values and send an exact,
  explicit wire value.
- Keep character persistence and voice transport responsibilities separate.

## Non-Goals

- Adding a user-facing voice picker.
- Discovering voices dynamically through `thread/realtime/listVoices`.
- Persisting a separate voice preference.
- Restarting or renegotiating an active voice session after an avatar change.
- Changing the voice prompt, realtime model, output modality, or WebRTC
  transport.
- Falling back silently to a different voice if Codex rejects the requested
  persona.
- Expanding support beyond the exact Codex version already required for Live
  Voice.

## Considered Approaches

### 1. Voice coordinator owns the preferred persona

`CharacterCoordinator` maps the active avatar to a typed voice persona and
configures `LiveVoiceCoordinator`. A newly created voice session captures that
preference and passes it through the existing remote-start path.

This is the selected approach. It keeps voice configuration with the component
that owns voice lifecycle, does not duplicate character state in `PetSession`,
and requires no persistence changes.

### 2. Pet session owns the selected persona

`CharacterCoordinator` could copy the avatar-derived persona into `PetSession`,
which would then pass it into `LiveVoiceCoordinator.start`.

This makes the call path explicit but gives `PetSession` a duplicate of state
already owned by character preferences. It also expands the central session
object for a concern it does not otherwise own.

### 3. Voice startup reads character preferences

The start path could load `CharacterPreferences` whenever voice begins.

This avoids an in-memory preference property but couples voice transport to
UserDefaults-backed character persistence. It also risks disagreement with the
coordinator's current in-memory state if saving fails or behavior changes.

## Architecture

### Typed persona

Add a native `LiveVoicePersona` raw-value enum beside the other Live Voice
models. The app supports only the two personas it intentionally uses:
`cove` and `maple`.

The Codex schema supports more voices, but mirroring the complete upstream enum
would add unused product surface. The app's exact-version gate already protects
this experimental integration.

### Avatar mapping

Provide one explicit mapping from `CharacterAvatar` to `LiveVoicePersona`:

```text
female -> maple
male   -> cove
```

The mapping remains derived state. It is not encoded into
`CharacterPreferences`, added to `PetPreferences`, or stored separately.

### Preferred and active voice

`LiveVoiceCoordinator` gains a preferred persona with a default of `cove` to
preserve the existing effective behavior for isolated coordinator use.
`CharacterCoordinator` synchronizes the preferred persona:

1. after loading character preferences and before the conversation can start
   voice; and
2. whenever `selectAvatar` changes the in-memory avatar.

`LiveVoiceCoordinator.start` captures the current preferred persona in its
newly created internal session. All asynchronous offer creation and remote
admission use that captured value. Later preference changes cannot mutate the
active session.

### RPC propagation

The captured persona is passed explicitly through:

1. `LiveVoiceRemoteServing.openRealtime`;
2. `CodexAppServer.openRealtime`; and
3. `CodexRequestFactory.startRealtimeParams`.

The final `thread/realtime/start` parameters always include:

```json
{
  "voice": "maple"
}
```

or:

```json
{
  "voice": "cove"
}
```

All existing parameters, validation, admission ordering, and response handling
remain unchanged.

## State Transitions

### App launch

1. `CharacterCoordinator` loads the persisted avatar.
2. It maps that avatar to a persona.
3. It updates the voice coordinator before exposing normal interaction.
4. The first voice session uses the persisted avatar's persona.

### Avatar change while voice is idle

1. Character preference changes and is persisted as today.
2. The preferred voice is updated to the new mapping.
3. The next voice session captures the new persona.

### Avatar change while voice is active

1. Character preference and preferred voice change normally.
2. The active voice session retains its previously captured persona.
3. No stop, restart, renegotiation, status change, or notification occurs.
4. The next voice session captures the new persona.

## Error Handling

The persona is a closed enum, so unsupported strings cannot be constructed by
normal app code. If Codex rejects an otherwise valid explicit persona, the
existing realtime-start failure path stops local media and presents the
existing retryable voice failure. The app does not retry without a voice or
silently substitute another persona.

No new persisted data means there is no migration or recovery path to add.

## Testing

Implementation follows test-driven development.

Focused tests will cover:

1. female maps to Maple and male maps to Cove;
2. the character coordinator applies the loaded avatar's persona at startup;
3. selecting a different avatar updates the preferred persona;
4. a voice session captures the preferred persona at start;
5. changing the preference while startup or a call is active does not alter the
   captured persona;
6. a subsequent session uses the updated persona; and
7. `thread/realtime/start` contains the exact expected `voice` string while
   preserving the existing request shape.

Test doubles conforming to `LiveVoiceRemoteServing` will record the persona
along with the existing thread ID and SDP offer. Existing lifecycle tests will
continue to verify admission, teardown, retry, and cancellation behavior.

After focused tests pass, run the complete `./scripts/check` gate.

## Documentation

Update the Live Voice section of the root README to state that the current
avatar selects the persona for new sessions and that changing avatars does not
alter an active call.

## Acceptance Criteria

- Starting Live Voice with the female avatar sends `voice: "maple"`.
- Starting Live Voice with the male avatar sends `voice: "cove"`.
- The persisted avatar determines the first voice session after launch.
- Changing avatars during a session does not restart it or change its captured
  voice.
- The next session after an avatar change uses the newly mapped voice.
- Existing text, voice, character, packaging, and release checks remain green.
