# Alive Character Behavior Design

**Status:** Approved design
**Date:** 2026-07-20

## Summary

Make the desktop character feel alive through a quiet, bounded behavior layer built on the existing VRM runtime. `Standard Idle` supplies continuous physiological movement. Semantic events and infrequent ambient opportunities select weighted one-shot VRMA gestures. Existing procedural blinking, gaze, pointer following, mouth movement, avatar loading, and rendering remain in place.

The design deliberately avoids a mood model, behavior tree, gaze choreography, persisted behavioral memory, content analysis, and asset-specific transition tuning. It adds only the state required to choose, schedule, start, and finish the approved reactions predictably.

## Goals

- Keep subtle movement present whenever normal animation is enabled.
- Make pointer entry, prolonged quiet, prolonged silent work, input requests, completion, failure, and exceptional success visibly distinct.
- Preserve variety with weighted random selection while avoiding conspicuous immediate repeats in larger pools.
- Keep native code semantic and renderer code behavioral.
- Prevent stale, stacked, or overly frequent reactions.
- Package and validate the expanded VRMA inventory reliably in development and production.
- Preserve the current manual Dancing setting as a separate opt-in behavior.

## Non-goals

- Inferring emotion, intent, or success quality from response text.
- Inferring exceptional success from task duration.
- A general-purpose behavior tree, mood system, or animation graph.
- Mesh raycasting for pointer entry.
- Eye-leading, head-following, gaze holds, notice delays, or settle phases.
- Per-motion crossfade durations, pose correction, root-motion correction, or hand-authored transition clips.
- Persisting selection history across launches.
- Lazy-loading individual gestures.
- Making `Idle Transition` production-ready.

## Current-system findings

The macOS layer turns Codex app-server state into privacy-safe `CharacterSnapshot` and `CharacterEvent` messages. A coalescing command queue sends them to a WKWebView. The TypeScript runtime validates the versioned protocol, maps state through `BehaviorDirector`, loads VRMAs through `AnimationController`, and applies animation plus procedural expression and gaze through `VrmBehaviorApplicator`.

The current behavior implementation already has useful boundaries, but several details must change for the expanded motion set:

- Most persistent modes currently resolve to the old standing idle; the talking motion is catalogued but deliberately falls back to idle.
- Completion currently becomes a dance after a 20-second pet-owned turn and a cooldown. Duration is not a reliable signal of exceptional success.
- The animation controller has a single shared 250 ms transition and already supports repeat and one-shot playback, but production cancellation is not wired through and there is no explicit "playback actually started" signal.
- Pointer position is already sent at a bounded rate and eased in the renderer. No separate pointer-entry event exists.
- The panel-side field is effectively unused, so its directional gaze is not trustworthy.
- Asset catalog, production verifier, Xcode inputs, Xcode outputs, and resource-copy script each hardcode the old inventory.
- Every proposed production VRMA parses as one finite VRM animation. `Standard Idle` has a clean loop. `Idle Transition` has substantial root displacement and a poor seam, so it must remain quarantined.
- Several one-shots differ substantially from the idle pose. A shared crossfade is still the cleanest policy, but both avatars require visual audition before release.

## Architecture

```text
Codex state and lifecycle events
             |
             v
CharacterStateAdapter         semantic facts and context only
             |
             v
Version 3 native/WebView protocol
             |
             v
BehaviorDirector              eligibility, clocks, priority, interruption
             |
             v
WeightedMotionSelector        pool, last-started motion, injected RNG
             |
             v
AnimationController           loading, crossfade, playback lifecycle
             |
             v
VrmBehaviorApplicator         body result plus existing expression and gaze
```

Responsibilities remain narrow:

- `CharacterStateAdapter` observes task, turn, request, and terminal facts. It does not choose a motion or infer emotional meaning.
- Protocol v3 carries current state, a context epoch, and semantic events.
- `BehaviorDirector` decides whether an opportunity is eligible and whether it may start, replace an ambient reaction, or become the one pending semantic event.
- `WeightedMotionSelector` performs one deterministic weighted draw from an eligible pool. It knows nothing about time, Codex state, playback, or gaze.
- `AnimationController` owns playback mechanics and reports started, completed, and cancelled lifecycle signals.
- `VrmBehaviorApplicator` continues to combine body motion with the existing procedural expression, blink, mouth, and broad gaze behavior.

## Protocol v3

Protocol version 3 makes the behavioral context explicit and removes unused distinctions.

### Context epoch

Every snapshot and event carries a monotonically increasing `contextEpoch`. Native increments it when the selected task changes or a new turn becomes active. Terminal and request events use the epoch of the turn that produced them.

The native command queue must deliver a matching snapshot before events for a new epoch. A newer snapshot invalidates a queued event only when its epoch differs; ordinary snapshot revisions within the same epoch do not erase that event. The renderer discards an event when its epoch does not equal the current snapshot epoch. When the epoch changes, the director clears its active reaction, pending event, long-work state, and ambient eligibility clocks before applying the new snapshot.

No wall-clock timestamp or event time-to-live is added.

### Event vocabulary

The renderer accepts these semantic events:

- `turnCompleted`
- `turnFailed`
- `turnInterrupted`
- `requestArrived`
- `exceptionalSuccess`

The exact event base is `protocolVersion`, `sequence`, `contextEpoch`, and `kind`; none of the approved events needs another payload field. The old `importance` field is removed because priority is fixed by semantic kind rather than supplied as a mutable native hint. The native one-event transport slot uses the same fixed order as the renderer, with interruption above failure, request, exceptional success, and completion, so transport coalescing cannot discard a more important control event.

`turnCompleted` no longer distinguishes standard, external, or celebration variants because those variants do not change the approved behavior. `explicitCelebration` and its dance payload are replaced by `exceptionalSuccess`. `turnInterrupted` is a control event with no gesture.

The exact snapshot is the current v2 snapshot plus `contextEpoch` and minus `panelSide`. Request states use the existing centered user/focused gaze categories rather than pretending to know an exact panel direction. The `dancing` snapshot flag remains because it controls the user-facing Dancing setting.

### Exceptional success producer

`CharacterStateAdapter` exposes an explicit exceptional-success entry point to replace its unused explicit-dance entry point. No automatic production caller is invented in this feature. A future trusted product signal may call it without changing the renderer policy. Ordinary completed turns always emit `turnCompleted`.

The old duration-and-cooldown celebration state, persistence, and completion variants are removed.

## Motion catalog and behavior policy

Asset facts and behavioral choices remain separate:

- A motion manifest owns stable ID, file path, loop mode, role, and production availability.
- Behavior policy owns event pools and weights.
- `Standard Idle` is the sole persistent base motion during normal operation.
- Every mapped gesture is a one-shot.
- The manual Dancing mode remains the one explicit persistent exception and continues to use its existing dance assets.
- `Idle Transition` is marked quarantined and is not copied into production resources.

All production motions are eagerly loaded with each avatar. The additional motion inventory is small enough that the simpler failure model and immediate playback are more valuable than per-gesture lazy loading.

### Weighted pools

| Opportunity | Motion | Weight |
|---|---|---:|
| Pointer entry | Standing Greeting | 5 |
| Pointer entry | Quick Formal Bow | 3 |
| Pointer entry | Thankful | 1 |
| Ready restlessness | Weight Shift | 10 |
| Ready restlessness | Neck Stretching | 4 |
| Ready restlessness | Looking Down | 3 |
| Ready restlessness | Look Around | 3 |
| Ready restlessness | Shoulder Rubbing | 3 |
| Ready restlessness | Happy | 2 |
| Ready restlessness | Looking Behind | 1 |
| Ready restlessness | Listening To Music | 1 |
| Ready restlessness | Texting | 1 |
| Ready restlessness | Bashful | 1 |
| Long work | Thinking | 8 |
| Long work | Excited | 1 |
| Request | Hand Raising | 1 |
| Completion | Acknowledging | 8 |
| Completion | Thoughtful Head Nod | 4 |
| Completion | Head Nod Yes | 4 |
| Completion | Lengthy Head Nod | 2 |
| Completion | Relieved Sigh | 2 |
| Failure | Thoughtful Head Shake | 8 |
| Failure | Shaking Head No | 4 |
| Failure | Reacting | 2 |
| Failure | Pouting | 1 |
| Exceptional success | Fist Pump | 6 |
| Exceptional success | Clapping | 2 |
| Exceptional success | Victory | 1 |

`Standard Idle` is never sampled.

### Selector semantics

Each pool stores one `lastStartedMotion` for the current runtime session.

1. The director confirms eligibility and available playback capacity before asking for a selection.
2. For a pool with three or more entries, the selector removes that pool's last-started motion when at least one alternative exists.
3. For one- and two-entry pools, it preserves the full pool. This keeps the intended weights and avoids forced alternation in the Thinking/Excited pool.
4. It performs exactly one cumulative weighted draw using an injected random function that returns a value in `[0, 1)`.
5. Selection does not update history. The pool records the motion only when `AnimationController` reports that its transition actually started.

There is no global history, shuffle bag, second draw, fallback chain, or persisted memory.

A pending semantic item stores the semantic event, not a preselected motion. Selection occurs only when that event receives the active slot, so it uses the latest per-pool history.

## Eligibility and timing

All clocks use the renderer's monotonic time source and are injectable in tests.

### Standing idle

`Standard Idle` loops whenever normal body animation is enabled and neither a one-shot nor manual Dancing is active. Streaming continues to use `Standard Idle` plus the existing procedural mouth movement; no separate talking body motion is needed.

After any one-shot, the controller returns directly to `Standard Idle` with the existing shared 250 ms crossfade. The same shared crossfade is used to enter one-shots. If audition shows a general transition problem, the single shared duration may be adjusted; the design does not introduce per-motion values.

### Pointer entry

Pointer entry is the existing pointer stream changing from `null` to a normalized point inside the avatar's interaction overlay. It does not use mesh or pixel hit testing.

A greeting may start only when:

- the mode is `ready`;
- Reduced Motion is off;
- manual Dancing is off;
- no reaction is active;
- the 120-second pointer-greeting cooldown has elapsed.

The cooldown starts when a pointer greeting actually starts. Pointer movement and the existing eased gaze continue normally whether or not a body greeting is eligible. Pointer greetings never queue.

### Ready-only restlessness

On entering a continuously eligible quiet period, the director samples one delay uniformly between four and six minutes. Eligibility requires:

- mode `ready`;
- pointer absent;
- Reduced Motion off;
- manual Dancing off;
- no active reaction and no pending semantic event.

If any condition becomes false, the quiet clock and sampled deadline are discarded. They restart only when all conditions become true again. When the deadline fires and playback starts, the clock is discarded; a fresh delay is sampled after the character returns to an eligible quiet state. Restlessness never queues.

### Long work

The director accumulates continuous time while the mode is `working` and `isStreaming` is false. After 25 seconds, it gets one opportunity to sample the Thinking pool. Streaming or leaving `working` resets the accumulated continuous time.

The opportunity may occur at most once per `contextEpoch`, even if the turn later returns to non-streaming work. If another reaction is active at the threshold, the opportunity is dropped rather than queued. Long-work reactions are suppressed by Reduced Motion or manual Dancing.

### Requests and terminal events

- `requestArrived` samples Hand Raising.
- `turnCompleted` samples the completion pool.
- `turnFailed` samples the failure pool.
- `exceptionalSuccess` samples the exceptional-success pool.
- `turnInterrupted` cancels reactions and returns quietly to the current persistent state.

Native continues to deduplicate terminal events and request IDs. Dedupe state resets when `contextEpoch` advances, bounding it to the current turn context. The renderer does not add another history structure beyond the one active reaction and one pending semantic event.

## Reaction coordination

Reactions fall into two scheduling classes:

- **Ambient:** pointer entry, ready restlessness, and long work.
- **Semantic:** request, completion, failure, and exceptional success.

The rules are:

1. Ambient reactions never queue and never interrupt another reaction.
2. A semantic event immediately preempts an active ambient reaction.
3. If no semantic reaction is active, the semantic event starts immediately.
4. If a semantic reaction is active, retain at most one pending semantic event.
5. Pending priority is failure, then request, then exceptional success, then completion. A newer event replaces an older pending event only when it has equal or higher priority.
6. A started semantic reaction normally finishes. Its pending successor starts after completion if the epoch still matches and motion is still allowed.
7. A context-epoch change, interruption, Reduced Motion activation, runtime disposal, or avatar replacement cancels active and pending reactions and returns to the correct persistent state.

Manual Dancing disables ambient opportunities. Semantic reactions may temporarily preempt Dancing and the explicit dance resumes afterward when it is still enabled.

The director still owns only one active reaction and one pending semantic event. It does not grow into a general queue.

When `renderPolicy` becomes `suspended`, the existing frame loop freezes an in-progress animation. The director clears pending events and timing opportunities, resets the restlessness and long-work clocks, and drops new events while suspended. On resume, a previously active animation continues from its frozen position; eligibility clocks restart from zero. The lower-frequency `idle` render policy remains behaviorally eligible.

## Playback lifecycle

`AnimationController` gains an explicit one-shot lifecycle contract:

- **started:** emitted when the transition to the chosen clip actually begins;
- **completed:** emitted after the one-shot finishes and the return transition is requested;
- **cancelled:** emitted when the request is invalidated before normal completion.

Callbacks are tied to the existing avatar generation so completion from a replaced avatar cannot mutate current behavior. Production cancellation must stop the current one-shot instead of remaining a no-op. Duplicate persistent requests remain idempotent.

The director uses `started` to update pool history and start pointer cooldown. It uses `completed` or `cancelled` to release the active slot. A failed or unavailable selection does not cause a re-roll.

## Gaze and expression

The feature reuses the existing procedural system:

- pointer gaze remains eased;
- ambient unattended gaze and blinking remain scheduled as today;
- speaking mouth movement remains procedural;
- persistent modes continue to choose broad expressions and gaze categories;
- request and terminal states may use the existing centered user/focused categories.

There is no separate notice pose, eye-leading phase, gaze target ray, hold duration, or settle animation. The VRMAs contain no expression or look-at tracks, so procedural face and gaze remain independent of body playback.

## Assets and packaging

A canonical manifest replaces hand-maintained motion facts. A small synchronization script generates the TypeScript catalog and exact production/Xcode resource allowlists from it. Generated outputs are committed so Xcode builds do not acquire a runtime Node dependency. Tests fail when generated files drift from the manifest.

Production Vite output copies only manifest-approved assets rather than the whole `public` tree. The Xcode resource script preserves its current safety checks, exact inventory comparison, hash/copy verification, and refusal of unsafe destinations.

The production catalog contains:

- both VRM avatars;
- `Standard Idle`;
- every gesture in the approved weighted pools;
- the existing assets required by manual Dancing.

Obsolete old idle, talking, nod, and shake motions leave the production catalog. `Idle Transition`, `.DS_Store`, development controls, source maps, tests, and unlisted assets are excluded from production output.

### Asset validation

Build or test validation checks every production VRMA for:

- exactly one parsed VRM animation;
- finite positive duration;
- nonempty humanoid tracks;
- no unexpected expression or look-at tracks;
- a valid manifest ID, path, role, and loop mode;
- pool references that resolve to available one-shot motions;
- one and only one production persistent idle.

Automated metadata checks catch structural problems, but they do not certify visual quality. Before release, every one-shot must be auditioned on both avatars for foot sliding, root displacement, hand/body intersections, framing, entry from idle, and return to idle. A motion that looks poor under the shared transition is removed from its pool instead of receiving a private correction system.

## Failure handling

- Invalid protocol messages continue to be rejected without partially applying them.
- A stale-epoch event is dropped quietly.
- An invalid manifest, unresolved pool ID, nonpositive weight, or generated-inventory mismatch fails tests and the production build.
- Eager asset-load failure uses the existing bounded runtime load-failure path.
- A one-shot that cannot start releases its slot, leaves selection history unchanged, returns to the correct persistent state, and is not re-rolled.
- Runtime disposal, context loss, avatar replacement, or animation cancellation cannot deliver a stale completion into the new generation.

## Testing strategy

### TypeScript unit tests

- Weighted interval boundaries with injected deterministic random values.
- No immediate repeat for pools with at least three entries.
- Preserved weights and possible repeats for one- and two-entry pools.
- History changes only on actual start.
- Pointer null-to-present detection, cooldown, readiness rules, and non-queueing.
- Four-to-six-minute quiet deadline, continuous-eligibility reset, and rescheduling.
- Twenty-five-second continuous non-streaming work threshold and once-per-epoch behavior.
- Ambient versus semantic preemption.
- Single pending semantic event and priority replacement.
- Epoch, interruption, Reduced Motion, disposal, and avatar replacement cancellation.
- Suspended render-policy clock reset, event suppression, and frozen-reaction resumption.
- Started, completed, cancelled, and stale-generation playback callbacks.
- Direct return to Standard Idle and resumption of manual Dancing.

### Protocol and native tests

- Exact-key protocol v3 validation in Swift and TypeScript.
- Context epoch increments for task and turn changes and is attached to emitted events.
- Matching snapshot precedes a new-epoch event.
- Request and terminal deduplication remains intact.
- Ordinary completion never emits exceptional success.
- Duration-based celebration state and persistence are absent.
- Interruption remains a quiet control event.

### Asset and build tests

- Manifest structure and behavior-policy references.
- Generated catalog and Xcode allowlists match the manifest exactly.
- Every production VRMA passes structural parsing checks.
- `Idle Transition` and unlisted public files are absent from production and embedded inventories.
- Production CSP, local-only resource policy, and exact output inventory still pass.
- The complete TypeScript test, typecheck, production build, embedded build, Swift test, and Xcode build checks pass in an environment with normal Xcode permissions.

### Manual acceptance pass

Run both avatars long enough to observe each pool and force every motion through a developer/test harness. Verify that:

- idle remains subtle and seamless;
- reactions do not stack or chatter;
- repeated triggers show useful variety;
- pointer entry does not retrigger on ordinary movement;
- requests and terminal outcomes are promptly legible;
- long work reacts once;
- quiet restlessness stays infrequent;
- manual Dancing still behaves as an explicit mode;
- Reduced Motion and paused animations suppress one-shots;
- every motion enters and exits acceptably with the shared crossfade.

## Acceptance criteria

The feature is complete when:

1. `Standard Idle` is the normal persistent body motion and every approved event uses its weighted one-shot pool.
2. Pools with at least three entries cannot immediately repeat their last-started motion; smaller pools preserve their weights.
3. Pointer, restlessness, and long-work opportunities obey the exact timing and eligibility rules above and never queue.
4. Semantic reactions preempt ambient reactions, retain no more than one pending semantic event, and cannot cross a context epoch.
5. Ordinary completion cannot trigger a dance or exceptional-success reaction through duration alone.
6. Interruption is quiet, while request, completion, failure, and explicit exceptional success use their approved pools.
7. The existing procedural gaze, blink, mouth, avatar, and manual Dancing behavior remain functional without a new gaze subsystem.
8. Production and Xcode packaging contain exactly the manifest-approved assets, with `Idle Transition` excluded.
9. Automated tests pass and all production one-shots have been visually accepted on both avatars.
