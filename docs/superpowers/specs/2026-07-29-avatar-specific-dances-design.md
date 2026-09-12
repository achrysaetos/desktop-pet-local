# Avatar-Specific Dances Design

**Status:** Approved

## Context

The character runtime currently treats Manual Dancing as a continuous replay of
the single production motion `arms_dance`, stored under
`Character/public/motions/`. That folder also contains a quarantined dance and
four unlisted legacy duplicates.

Seven replacement VRMA assets now live under `Character/public/dances/`:

- Female: `female-i.vrma` through `female-v.vrma`
- Male: `male-i.vrma` and `male-ii.vrma`

The old `motions/` folder is retired. Female avatars must never bind or play
male dances, and male avatars must never bind or play female dances.

## Goals

- Make the seven new files the only Manual Dancing motions.
- Encode avatar compatibility explicitly in the asset manifest.
- Prevent incompatible dances from being bound to or played on an avatar.
- Rotate through each avatar's dances without an immediate repeat.
- Delete `Character/public/motions/` and remove it from active source,
  generated packaging metadata, tests, and current documentation.
- Preserve existing interruption, Reduced Motion, suspension, avatar-switch,
  crossfade, and renderer-fallback behavior.

## Non-Goals

- Do not change the native character protocol or add a dance picker.
- Do not change semantic, ambient, or persistent motion selection.
- Do not lazy-load dance files independently. The repository may preload all
  production VRMA data once so avatar switching remains immediate, but an
  incompatible dance must never become a clip or action for the active model.
- Do not rewrite historical design and implementation records that describe the
  old system.

## Asset Manifest

Add these production one-shot records:

| ID | Label | Path | Compatible avatar |
|---|---|---|---|
| `female_dance_i` | `Female Dance I` | `dances/female-i.vrma` | `female` |
| `female_dance_ii` | `Female Dance II` | `dances/female-ii.vrma` | `female` |
| `female_dance_iii` | `Female Dance III` | `dances/female-iii.vrma` | `female` |
| `female_dance_iv` | `Female Dance IV` | `dances/female-iv.vrma` | `female` |
| `female_dance_v` | `Female Dance V` | `dances/female-v.vrma` | `female` |
| `male_dance_i` | `Male Dance I` | `dances/male-i.vrma` | `male` |
| `male_dance_ii` | `Male Dance II` | `dances/male-ii.vrma` | `male` |

Each record carries:

```json
{
  "kind": "dance",
  "avatars": ["female"]
}
```

in addition to the existing motion fields. Shared motions omit both fields.
`arms_dance` and `snake_dance` leave the manifest.

Manifest validation must enforce:

- `kind` and `avatars` either both appear or both remain absent.
- The only specialized kind is `dance`.
- A dance is a production, one-shot, once-looping motion under `dances/`.
- `avatars` is non-empty, duplicate-free, and contains only declared avatar
  IDs.
- Every declared avatar has at least one compatible dance.
- Motion paths may use only `motions-v2/` or `dances/`; the retired `motions/`
  root is rejected.

The generated catalog preserves `kind` and `avatars` for specialized records.
The resulting inventory has 34 production motions and three quarantined
motions.

## Catalog API

The hand-written catalog layer derives three small helpers from generated
metadata:

- `motionDefinitionsForAvatar(avatar)` returns every shared motion plus only
  dances compatible with that avatar.
- `danceMotionsForAvatar(avatar)` returns that avatar's dance definitions.
- `isMotionCompatibleWithAvatar(motion, avatar)` returns true for shared
  motions and for explicitly compatible dances.

Compatibility is data-driven. Runtime code must not infer gender from file
names or duplicate dance IDs in policy arrays.

## Runtime Selection

`BehaviorDirector.reconcileContinuousDance()` selects from
`danceMotionsForAvatar(snapshot.avatar)` with equal weights and the existing
weighted selector. It remembers the most recently started dance separately for
each avatar and excludes it when another compatible choice exists.

Selection occurs whenever Manual Dancing begins or the current dance settles.
Existing behavior remains unchanged:

- Semantic work may preempt dancing and dancing resumes afterward.
- Reduced Motion and suspended rendering suppress dance starts.
- Turning Dancing off cancels an active dance.
- Changing avatars cancels current body work; reconciliation then selects from
  the new avatar's pool.
- A rejected playback request is not retried in a loop.

## Playback Enforcement

`AnimationController` receives the avatar ID when constructing a playback
bundle and creates clips/actions from `motionDefinitionsForAvatar(avatar)`.
Consequently, a female bundle contains no male dance actions and a male bundle
contains no female dance actions.

`requestMotion` also calls `isMotionCompatibleWithAvatar` before changing
playback state. An incompatible direct or future request returns `false`.
This guard makes the catalog rule authoritative even outside
`BehaviorDirector`.

The asset repository may retain its existing single preload cache containing
all production VRMA data. Cached animation data is avatar-independent; model
usage begins only when the controller creates a clip against a VRM.

## Development Audition UI

The development page retains all production motion buttons so both catalogs can
be auditioned in one session. After an avatar selection, incompatible dance
buttons are disabled. Shared motions and dances compatible with the selected
avatar remain enabled.

## Packaging and Deletion

Delete all six files under `Character/public/motions/` and remove the directory.
Regenerate:

- `Character/src/catalog.generated.ts`
- `Character/generated/catalog-assets.sh`
- `Character/XcodeCharacterInputs.xcfilelist`
- `Character/XcodeCharacterOutputs.xcfilelist`
- `Character/Embedded/`

Xcode packaging creates and verifies `dances/` and `motions-v2/`, never
`motions/`. Production verification expects two models, 34 motions, and the
three embedded renderer files.

Current README and build documentation must describe avatar-specific Manual
Dancing and omit `public/motions/`. Historical specifications and plans remain
unchanged as records of prior behavior.

## Failure Handling

- Invalid or incomplete compatibility metadata fails asset synchronization.
- A missing dance pool for an avatar fails manifest validation.
- Malformed VRMA files fail the existing structural motion validation.
- Incompatible runtime requests are rejected without changing active playback.
- Asset loading or clip construction failures retain the existing renderer
  recovery and native fallback behavior.

## Testing

Implementation follows a red-green-refactor sequence.

1. Manifest tests prove the exact new inventory and reject incomplete
   metadata, duplicate or unknown avatar IDs, dance metadata on a shared or
   nonproduction record, dance files outside `dances/`, and an empty avatar
   dance pool.
2. Catalog tests prove female and male dance pools are disjoint and shared
   motions remain compatible with both avatars.
3. Behavior tests prove each avatar selects only its pool, avoids immediate
   repeats, resumes with the correct pool after semantic preemption, and
   switches pools after an avatar change.
4. Controller tests prove incompatible requests are rejected and playback
   bundles create only shared plus compatible actions.
5. The development page calls the tested catalog compatibility helper when
   updating button state; TypeScript type checking and both character builds
   cover that integration.
6. Asset and packaging tests prove all seven dances validate and ship, the
   retired folder is absent, and generated artifacts are synchronized.
7. The complete `./scripts/check` gate proves Swift tests, the Release app
   build, TypeScript tests/type checking, production packaging, and embedded
   byte identity.

## Acceptance Criteria

- Female avatars bind and play only the five female dances.
- Male avatars bind and play only the two male dances.
- Manual Dancing does not immediately repeat a dance when another compatible
  option exists.
- No active source, manifest record, generated build list, production bundle,
  current README, or test fixture depends on `Character/public/motions/`.
- `Character/public/motions/` does not exist.
- The complete repository verification gate passes.
