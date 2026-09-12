# Avatar-Specific Dances Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the retired shared dance assets with five female-only and two male-only dances, enforce compatibility at catalog and playback boundaries, and remove `Character/public/motions/`.

**Architecture:** The asset manifest is the sole source of dance classification and avatar compatibility. Generated catalog metadata feeds small typed query helpers; `BehaviorDirector` selects only from the active avatar's pool, while `AnimationController` independently prevents incompatible clips and requests. Existing asset preloading, animation lifecycle, native protocol, and renderer recovery remain unchanged.

**Tech Stack:** Swift 6/XCTest, TypeScript 6 strict mode, Vitest 4, Vite 8, Three.js 0.180, `@pixiv/three-vrm` 3.5.5, `@pixiv/three-vrm-animation` 3.5.5, Bash/Xcode file lists.

## Global Constraints

- Do not add dependencies or change the native character protocol.
- Use these exact motion IDs: `female_dance_i`, `female_dance_ii`, `female_dance_iii`, `female_dance_iv`, `female_dance_v`, `male_dance_i`, and `male_dance_ii`.
- Specialized manifest records carry both `kind: "dance"` and a non-empty `avatars` array; shared records carry neither field.
- Compatibility comes only from manifest metadata, never file-name inference or duplicated policy arrays.
- Shared motions remain compatible with both avatars.
- Female playback bundles contain no male dance actions; male playback bundles contain no female dance actions.
- Equal-weight dance selection avoids the most recently started dance when another compatible dance exists.
- All six files under `Character/public/motions/` are deleted; historical files under `docs/superpowers/` are not rewritten.
- Use test-first red-green-refactor cycles and commit each completed task.

## File Structure

- `Character/asset-manifest.json`: authoritative asset inventory and dance compatibility metadata.
- `Character/scripts/sync-asset-manifest.mjs`: validates the manifest and renders TypeScript, shell, and Xcode artifacts.
- `Character/scripts/sync-asset-manifest.test.mjs`: manifest-schema, inventory, and generated-artifact behavior tests.
- `Character/src/catalog.generated.ts`: generated immutable records; never edit by hand.
- `Character/src/catalog.ts`: typed catalog queries and compatibility helpers.
- `Character/src/catalog.test.ts`: primary catalog behavior tests.
- `Character/src/productionCatalog.test.ts`: production inventory contract.
- `Character/src/behaviorDirector.ts`: continuous dance selection and no-repeat history.
- `Character/src/behaviorDirector.test.ts`: avatar-specific selection and lifecycle tests.
- `Character/src/animationController.ts`: per-avatar clip/action construction and request rejection.
- `Character/src/animationController.test.ts`: controller compatibility and transition tests.
- `Character/src/main.ts`: development audition controls.
- `Character/scripts/build-xcode-resources.test.mjs`: exact packaged resource inventory.
- `Character/scripts/production-contract.test.mjs`: absence of the retired source folder.
- `DesktopPetTests/CharacterRuntimeAssetSchemeTests.swift`: current asset-scheme fixture path.
- `Character/README.md`: current asset and audition policy.
- `Character/generated/catalog-assets.sh`, `Character/XcodeCharacterInputs.xcfilelist`, `Character/XcodeCharacterOutputs.xcfilelist`, and `Character/Embedded/`: regenerated artifacts.

---

### Task 1: Manifest Compatibility Schema and Typed Catalog Queries

This task introduces compatibility metadata while temporarily retaining
`arms_dance` and `snake_dance`. Keeping the legacy records for this task leaves
all existing runtime callers valid until Tasks 2 and 3 migrate them.

**Files:**
- Modify: `Character/scripts/sync-asset-manifest.test.mjs`
- Modify: `Character/scripts/sync-asset-manifest.mjs`
- Modify: `Character/asset-manifest.json`
- Modify: `Character/src/catalog.test.ts`
- Modify: `Character/src/productionCatalog.test.ts`
- Modify: `Character/src/catalog.ts`
- Modify: `Character/scripts/build-xcode-resources.test.mjs`
- Regenerate: `Character/src/catalog.generated.ts`
- Regenerate: `Character/generated/catalog-assets.sh`
- Regenerate: `Character/XcodeCharacterInputs.xcfilelist`
- Regenerate: `Character/XcodeCharacterOutputs.xcfilelist`

**Interfaces:**
- Produces: `export type MotionDefinition`
- Produces: `export type DanceMotionDefinition`
- Produces: `motionDefinitionsForAvatar(avatar: AvatarId): readonly MotionDefinition[]`
- Produces: `danceMotionsForAvatar(avatar: AvatarId): readonly DanceMotionDefinition[]`
- Produces: `isMotionCompatibleWithAvatar(id: MotionId, avatar: AvatarId): boolean`
- Consumes: existing `AVATARS`, `MOTIONS`, `MotionId`, and `AvatarId`

- [ ] **Step 1: Write failing manifest-schema and inventory tests**

Add a self-contained valid specialized manifest fixture to
`sync-asset-manifest.test.mjs`:

```javascript
function validSpecializedManifest() {
  return {
    avatars: [
      { id: "female", label: "Female", path: "models/female.vrm" },
      { id: "male", label: "Male", path: "models/male.vrm" },
    ],
    motions: [
      {
        id: "standing_idle",
        label: "Idle",
        path: "motions-v2/Standard Idle.vrma",
        role: "persistent",
        loop: "repeat",
        availability: "production",
      },
      {
        id: "female_dance_i",
        label: "Female Dance I",
        path: "dances/female-i.vrma",
        role: "oneShot",
        loop: "once",
        availability: "production",
        kind: "dance",
        avatars: ["female"],
      },
      {
        id: "male_dance_i",
        label: "Male Dance I",
        path: "dances/male-i.vrma",
        role: "oneShot",
        loop: "once",
        availability: "production",
        kind: "dance",
        avatars: ["male"],
      },
    ],
  };
}
```

Add tests with literal expected failures:

```javascript
it("accepts explicit dance compatibility metadata", () => {
  expect(validateManifest(validSpecializedManifest())).toEqual([]);
});

it("rejects incomplete and invalid dance compatibility", () => {
  const missingAvatars = validSpecializedManifest();
  delete missingAvatars.motions[1].avatars;

  const duplicateAvatar = validSpecializedManifest();
  duplicateAvatar.motions[1].avatars = ["female", "female"];

  const unknownAvatar = validSpecializedManifest();
  unknownAvatar.motions[1].avatars = ["other"];

  const specializedPersistent = validSpecializedManifest();
  specializedPersistent.motions[0].kind = "dance";
  specializedPersistent.motions[0].avatars = ["female"];

  const wrongRoot = validSpecializedManifest();
  wrongRoot.motions[1].path = "motions/female-i.vrma";

  expect(validateManifest(missingAvatars)).toContain(
    "motions[1] kind and avatars must appear together",
  );
  expect(validateManifest(duplicateAvatar)).toContain(
    'motions[1].avatars must not contain duplicate avatar "female"',
  );
  expect(validateManifest(unknownAvatar)).toContain(
    'motions[1].avatars contains unknown avatar "other"',
  );
  expect(validateManifest(specializedPersistent)).toContain(
    "motions[0] dance motions must be production one-shots with loop once",
  );
  expect(validateManifest(wrongRoot)).toContain(
    "motions[1] dance motions must use dances/",
  );
});

it("requires one production dance for every declared avatar", () => {
  const manifestWithoutMaleDance = validSpecializedManifest();
  manifestWithoutMaleDance.motions.pop();

  expect(validateManifest(manifestWithoutMaleDance)).toContain(
    'avatar "male" must have at least one production dance',
  );
});
```

Extend the real-manifest inventory expectation with the seven exact new IDs.
At this intermediate stage expect 35 production motions, 34 one-shots, and the
existing four quarantined records.

- [ ] **Step 2: Run the manifest tests and verify the new contract fails**

Run:

```bash
cd Character
npm test -- scripts/sync-asset-manifest.test.mjs
```

Expected: FAIL because `kind` and `avatars` are rejected as unknown keys and
the actual manifest does not contain the seven dance records.

- [ ] **Step 3: Implement optional-key and compatibility validation**

Change `validateKeys` to distinguish required and optional keys:

```javascript
function validateKeys(errors, record, requiredKeys, name, optionalKeys = []) {
  if (!isObject(record)) {
    errors.push(`${name} must be an object`);
    return false;
  }

  const allowedKeys = [...requiredKeys, ...optionalKeys];
  for (const key of Object.keys(record)) {
    if (!allowedKeys.includes(key)) {
      errors.push(`${name} has unknown key "${key}"`);
    }
  }
  for (const key of requiredKeys) {
    if (!(key in record)) {
      errors.push(`${name} is missing key "${key}"`);
    }
  }
  return true;
}
```

For motion validation, pass `["kind", "avatars"]` as optional keys. Build a
`Set` of declared avatar IDs and enforce these branches:

```javascript
const hasKind = Object.hasOwn(motion, "kind");
const hasAvatars = Object.hasOwn(motion, "avatars");
if (hasKind !== hasAvatars) {
  errors.push(`${name} kind and avatars must appear together`);
}
if (hasKind && hasAvatars) {
  if (motion.kind !== "dance") {
    errors.push(`${name}.kind must be "dance"`);
  }
  if (!Array.isArray(motion.avatars) || motion.avatars.length === 0) {
    errors.push(`${name}.avatars must be a non-empty array`);
  } else {
    const seenAvatars = new Set();
    for (const avatar of motion.avatars) {
      if (seenAvatars.has(avatar)) {
        errors.push(`${name}.avatars must not contain duplicate avatar "${avatar}"`);
      }
      seenAvatars.add(avatar);
      if (!avatarIds.has(avatar)) {
        errors.push(`${name}.avatars contains unknown avatar "${avatar}"`);
      }
    }
  }
  if (
    motion.availability !== "production" ||
    motion.role !== "oneShot" ||
    motion.loop !== "once"
  ) {
    errors.push(`${name} dance motions must be production one-shots with loop once`);
  }
  if (typeof motion.path === "string" && !motion.path.startsWith("dances/")) {
    errors.push(`${name} dance motions must use dances/`);
  }
}
```

Dance records reject any path outside `dances/`. The final all-motion root
restriction is enabled in Task 4 after the two legacy manifest records have
been removed. After validating all motions, collect production dance avatar
IDs and emit:

```javascript
errors.push(`avatar "${avatarId}" must have at least one production dance`);
```

for each declared avatar with no production dance.

- [ ] **Step 4: Add the seven manifest records without removing legacy records**

Append these records before `arms_dance`:

```json
{ "id": "female_dance_i", "label": "Female Dance I", "path": "dances/female-i.vrma", "role": "oneShot", "loop": "once", "availability": "production", "kind": "dance", "avatars": ["female"] },
{ "id": "female_dance_ii", "label": "Female Dance II", "path": "dances/female-ii.vrma", "role": "oneShot", "loop": "once", "availability": "production", "kind": "dance", "avatars": ["female"] },
{ "id": "female_dance_iii", "label": "Female Dance III", "path": "dances/female-iii.vrma", "role": "oneShot", "loop": "once", "availability": "production", "kind": "dance", "avatars": ["female"] },
{ "id": "female_dance_iv", "label": "Female Dance IV", "path": "dances/female-iv.vrma", "role": "oneShot", "loop": "once", "availability": "production", "kind": "dance", "avatars": ["female"] },
{ "id": "female_dance_v", "label": "Female Dance V", "path": "dances/female-v.vrma", "role": "oneShot", "loop": "once", "availability": "production", "kind": "dance", "avatars": ["female"] },
{ "id": "male_dance_i", "label": "Male Dance I", "path": "dances/male-i.vrma", "role": "oneShot", "loop": "once", "availability": "production", "kind": "dance", "avatars": ["male"] },
{ "id": "male_dance_ii", "label": "Male Dance II", "path": "dances/male-ii.vrma", "role": "oneShot", "loop": "once", "availability": "production", "kind": "dance", "avatars": ["male"] }
```

- [ ] **Step 5: Preserve optional metadata in generated catalog records**

Change `renderEntries` to render only fields that exist:

```javascript
function renderEntries(records, fields) {
  return records.map((record) => {
    const renderedFields = fields
      .filter((field) => Object.hasOwn(record, field))
      .map((field) => `${field}: ${JSON.stringify(record[field])}`);
    return `  { ${renderedFields.join(", ")} },`;
  }).join("\n");
}
```

Render production and quarantined motion entries with:

```javascript
["id", "label", "path", "role", "loop", "kind", "avatars"]
```

Add the `Character/dances` directory to generated Xcode outputs. Retain the
legacy `Character/motions` directory until Task 4 removes its last manifest
record.

- [ ] **Step 6: Regenerate manifest-derived artifacts**

Run:

```bash
cd Character
npm run sync:assets
```

Expected: the generated catalog contains all seven records with literal
`kind`/`avatars` fields, and both `dances/` and the temporary legacy
`motions/` paths appear in generated packaging artifacts.

- [ ] **Step 7: Write failing typed catalog-query tests**

In `catalog.test.ts`, import the three new helpers and add:

```typescript
it("derives disjoint avatar-specific dance pools from manifest metadata", () => {
  expect(danceMotionsForAvatar("female").map(({ id }) => id)).toEqual([
    "female_dance_i",
    "female_dance_ii",
    "female_dance_iii",
    "female_dance_iv",
    "female_dance_v",
  ]);
  expect(danceMotionsForAvatar("male").map(({ id }) => id)).toEqual([
    "male_dance_i",
    "male_dance_ii",
  ]);
});

it("keeps shared motions compatible while separating specialized dances", () => {
  expect(isMotionCompatibleWithAvatar("standing_idle", "female")).toBe(true);
  expect(isMotionCompatibleWithAvatar("standing_idle", "male")).toBe(true);
  expect(isMotionCompatibleWithAvatar("female_dance_i", "female")).toBe(true);
  expect(isMotionCompatibleWithAvatar("female_dance_i", "male")).toBe(false);
  expect(isMotionCompatibleWithAvatar("male_dance_i", "male")).toBe(true);
  expect(isMotionCompatibleWithAvatar("male_dance_i", "female")).toBe(false);

  expect(
    motionDefinitionsForAvatar("female").some(({ id }) => id === "male_dance_i"),
  ).toBe(false);
  expect(
    motionDefinitionsForAvatar("male").some(({ id }) => id === "female_dance_i"),
  ).toBe(false);
});
```

- [ ] **Step 8: Run catalog tests and verify missing exports fail**

Run:

```bash
cd Character
npm test -- src/catalog.test.ts
```

Expected: FAIL because the catalog does not export the new helpers.

- [ ] **Step 9: Implement typed catalog queries**

In `catalog.ts`, export the existing `MotionDefinition` type and add:

```typescript
export type MotionDefinition = (typeof MOTIONS)[number];
export type DanceMotionDefinition =
  Extract<MotionDefinition, { kind: "dance" }>;

export function isMotionCompatibleWithAvatar(
  id: MotionId,
  avatar: AvatarId,
): boolean {
  const definition = motionDefinition(id);
  return !("avatars" in definition) ||
    definition.avatars.some((candidate) => candidate === avatar);
}

export function motionDefinitionsForAvatar(
  avatar: AvatarId,
): readonly MotionDefinition[] {
  return MOTIONS.filter(({ id }) => isMotionCompatibleWithAvatar(id, avatar));
}

export function danceMotionsForAvatar(
  avatar: AvatarId,
): readonly DanceMotionDefinition[] {
  return MOTIONS.filter(
    (motion): motion is DanceMotionDefinition =>
      "kind" in motion &&
      motion.kind === "dance" &&
      motion.avatars.some((candidate) => candidate === avatar),
  );
}
```

- [ ] **Step 10: Update intermediate inventory and staging expectations**

Update `catalog.test.ts`, `productionCatalog.test.ts`, and
`sync-asset-manifest.test.mjs` to expect 35 production motions, 34 one-shots,
and four quarantined motions during this migration task. Update
`build-xcode-resources.test.mjs` to expect both `dances/` and the temporary
`motions/` directory, plus all manifest-approved files.

- [ ] **Step 11: Run the focused schema, catalog, staging, and type gates**

Run:

```bash
cd Character
npm test -- scripts/sync-asset-manifest.test.mjs src/catalog.test.ts src/productionCatalog.test.ts scripts/build-xcode-resources.test.mjs
npm run typecheck
npm run validate:motions
```

Expected: PASS; motion validation reports 35 production motion assets.

- [ ] **Step 12: Commit the compatibility foundation**

```bash
git add Character/asset-manifest.json Character/scripts/sync-asset-manifest.mjs Character/scripts/sync-asset-manifest.test.mjs Character/scripts/build-xcode-resources.test.mjs Character/src/catalog.ts Character/src/catalog.test.ts Character/src/productionCatalog.test.ts Character/src/catalog.generated.ts Character/generated/catalog-assets.sh Character/XcodeCharacterInputs.xcfilelist Character/XcodeCharacterOutputs.xcfilelist
git commit -m "feat: add avatar-specific dance catalog"
```

---

### Task 2: Avatar-Specific Continuous Dance Selection

**Files:**
- Modify: `Character/src/behaviorDirector.test.ts`
- Modify: `Character/src/behaviorDirector.ts`

**Interfaces:**
- Consumes: `danceMotionsForAvatar(avatar: AvatarId)`
- Consumes: `selectWeightedMotion(pool, lastStarted, random)`
- Produces: continuous equal-weight selection with per-avatar no-repeat history

- [ ] **Step 1: Replace legacy dance tests with failing avatar-specific cases**

Replace the sole-dance test with:

```typescript
it("cycles female dances without an immediate repeat", () => {
  const harness = createHarness({ random: () => 0 });
  harness.director.setSnapshot(makeSnapshot(1n, {
    avatar: "female",
    dancing: true,
  }));

  expect(harness.reactions[0]?.reaction.motion).toBe("female_dance_i");
  harness.start(0);
  harness.complete(0);

  expect(harness.reactions[1]?.reaction.motion).toBe("female_dance_ii");
});

it("cycles only male dances for a male avatar", () => {
  const harness = createHarness({ random: () => 0 });
  harness.director.setSnapshot(makeSnapshot(1n, {
    avatar: "male",
    dancing: true,
  }));

  expect(harness.reactions[0]?.reaction.motion).toBe("male_dance_i");
  harness.start(0);
  harness.complete(0);

  expect(harness.reactions[1]?.reaction.motion).toBe("male_dance_ii");
});

it("switches dance pools when the avatar changes", () => {
  const harness = createHarness({ random: () => 0 });
  harness.director.setSnapshot(makeSnapshot(1n, {
    avatar: "female",
    dancing: true,
  }));
  harness.start(0);

  harness.director.setSnapshot(makeSnapshot(2n, {
    avatar: "male",
    dancing: true,
  }));

  expect(harness.cancelReaction).toHaveBeenCalledOnce();
  expect(harness.reactions.map(({ reaction }) => reaction.motion)).toEqual([
    "female_dance_i",
    "male_dance_i",
  ]);
});
```

Update semantic-preemption expectations so a started `female_dance_i` resumes
as `female_dance_ii`. Update the rejected-dance test to expect one
`female_dance_i` attempt and one random draw.

- [ ] **Step 2: Run behavior tests and verify hardcoded `arms_dance` fails**

Run:

```bash
cd Character
npm test -- src/behaviorDirector.test.ts
```

Expected: FAIL because `reconcileContinuousDance()` still always requests
`arms_dance`.

- [ ] **Step 3: Add per-avatar started-dance history**

Import `AvatarId`, `danceMotionsForAvatar`, and `WeightedMotion`. Add:

```typescript
private readonly lastStartedDanceByAvatar =
  new Map<AvatarId, OneShotMotionId>();
```

In the accepted reaction's `started` callback, retain existing semantic and
ambient pool history, then record a dance only while the same reaction
generation is active:

```typescript
if (pool !== null) {
  this.lastStartedByPool.set(pool, motion);
  if (pool === "pointerEntry") {
    this.pointerGreetingAvailableAt =
      this.options.clock.nowMilliseconds() + 120_000;
  }
} else if (reactionClass === "dance" && this.snapshot !== null) {
  this.lastStartedDanceByAvatar.set(this.snapshot.avatar, motion);
}
```

- [ ] **Step 4: Select from the active avatar's equal-weight pool**

Replace the hardcoded dance start with:

```typescript
const avatar = this.snapshot.avatar;
const candidates: readonly WeightedMotion[] = danceMotionsForAvatar(avatar)
  .map(({ id }) => ({ motion: id, weight: 1 }));
const motion = selectWeightedMotion(
  candidates,
  this.lastStartedDanceByAvatar.get(avatar) ?? null,
  this.options.random,
);
this.startReaction("dance", null, null, motion);
```

The manifest validator guarantees a non-empty pool for each avatar, so do not
add a runtime fallback dance.

- [ ] **Step 5: Run behavior tests and type checking**

Run:

```bash
cd Character
npm test -- src/behaviorDirector.test.ts src/weightedMotionSelector.test.ts
npm run typecheck
```

Expected: PASS. The behavior test must show female IDs only for female
snapshots, male IDs only for male snapshots, and no immediate repeat after a
reported start.

- [ ] **Step 6: Commit selection behavior**

```bash
git add Character/src/behaviorDirector.ts Character/src/behaviorDirector.test.ts
git commit -m "feat: select dances for active avatar"
```

---

### Task 3: Playback Enforcement and Audition Controls

**Files:**
- Modify: `Character/src/animationController.test.ts`
- Modify: `Character/src/animationController.ts`
- Modify: `Character/src/main.ts`

**Interfaces:**
- Consumes: `motionDefinitionsForAvatar(avatar: AvatarId)`
- Consumes: `isMotionCompatibleWithAvatar(id: MotionId, avatar: AvatarId)`
- Produces: playback bundles containing shared motions plus compatible dances
- Produces: `requestMotion` rejection for incompatible dances

- [ ] **Step 1: Write failing bundle and request compatibility tests**

Add to `animationController.test.ts`:

```typescript
it("builds and accepts only dances compatible with the active avatar", async () => {
  const harness = createHarness();
  await harness.controller.initialize("female");

  const femaleClipIds = harness.createdClips
    .filter(({ vrm }) => vrm === harness.avatars.female)
    .map(({ id }) => id);
  expect(femaleClipIds).toContain("female_dance_i");
  expect(femaleClipIds).not.toContain("male_dance_i");

  const rejectedMaleDance = lifecycleSpy();
  expect(
    harness.controller.requestMotion("male_dance_i", rejectedMaleDance),
  ).toBe(false);
  expect(rejectedMaleDance.started).not.toHaveBeenCalled();
  expect(rejectedMaleDance.cancelled).not.toHaveBeenCalled();

  await harness.controller.switchAvatar("male");
  const maleClipIds = harness.createdClips
    .filter(({ vrm }) => vrm === harness.avatars.male)
    .map(({ id }) => id);
  expect(maleClipIds).toContain("male_dance_i");
  expect(maleClipIds).not.toContain("female_dance_i");
});
```

Mechanically replace legacy `arms_dance` fixtures in this test file with
`female_dance_i`; the harness initializes the female avatar in those cases, so
the replacement remains compatible and preserves each transition test's
purpose.

Import `motionDefinitionsForAvatar` and update the existing bundle-size
assertions:

```typescript
expect(harness.clips.size).toBe(
  motionDefinitionsForAvatar("female").length,
);

const femaleMotionCount = motionDefinitionsForAvatar("female").length;
const maleMotionCount = motionDefinitionsForAvatar("male").length;
expect(harness.createdClips).toHaveLength(
  femaleMotionCount + maleMotionCount,
);
expect(
  harness.createdClips.slice(femaleMotionCount).map(({ vrm }) => vrm),
).toEqual(Array(maleMotionCount).fill(harness.avatars.male));
```

For the superseded-load case, expect only
`motionDefinitionsForAvatar("female").length` clips because the late male VRM
is discarded before bundle construction.

- [ ] **Step 2: Run controller tests and verify incompatible actions exist**

Run:

```bash
cd Character
npm test -- src/animationController.test.ts
```

Expected: FAIL because both avatar bundles currently create all motion actions,
and a female controller accepts `male_dance_i`.

- [ ] **Step 3: Build playback bundles from compatible definitions**

Import `motionDefinitionsForAvatar` and
`isMotionCompatibleWithAvatar`. Change:

```typescript
const replacement = this.buildBundle(vrm);
```

to:

```typescript
const replacement = this.buildBundle(vrm, id);
```

Change the bundle signature and loop:

```typescript
private buildBundle(vrm: VRM, avatar: AvatarId): PlaybackBundle {
  for (const { id } of motionDefinitionsForAvatar(avatar)) {
    const animation = this.motions.get(id);
    if (animation === undefined) {
      throw new Error(`Missing cached motion: ${id}`);
    }
    const clip = this.options.adapters.createClip(id, animation, vrm);
    if (
      !Number.isFinite(clip.duration) ||
      clip.duration <= 0 ||
      clip.tracks.length === 0
    ) {
      throw new Error(`Motion ${id} produced an empty animation clip`);
    }
    clip.name = id;
    clips.set(id, clip);
    actions.set(id, mixer.clipAction(clip));
  }
}
```

Do not change `AssetRepository.loadMotions()`: it continues caching all
production VRMA data once for fast avatar switching.

- [ ] **Step 4: Reject incompatible motion requests before lifecycle mutation**

After the existing ready/bundle guards and before reading the motion role, add:

```typescript
const avatar = this.state.avatar;
if (avatar === null || !isMotionCompatibleWithAvatar(id, avatar)) {
  return false;
}
```

This must run before creating ownership, changing `persistentMotion`, or
starting a transition.

- [ ] **Step 5: Disable incompatible development audition buttons**

Import `isMotionCompatibleWithAvatar` in `main.ts`. Change the render loop to:

```typescript
for (const [id, button] of motionButtons) {
  button.disabled = snapshot.avatar === null ||
    !isMotionCompatibleWithAvatar(id, snapshot.avatar);
  button.setAttribute("aria-pressed", String(snapshot.motion === id));
}
```

Do not hide buttons: keeping all records visible lets developers switch avatars
and audition both catalogs in one page.

- [ ] **Step 6: Run controller, catalog, type, and development-build gates**

Run:

```bash
cd Character
npm test -- src/animationController.test.ts src/catalog.test.ts
npm run typecheck
npm run build
```

Expected: PASS. The development build compiles `main.ts` with the compatibility
helper and the controller tests prove incompatible actions are absent.

- [ ] **Step 7: Commit playback enforcement**

```bash
git add Character/src/animationController.ts Character/src/animationController.test.ts Character/src/main.ts
git commit -m "feat: enforce avatar dance compatibility"
```

---

### Task 4: Retire the Legacy Motion Folder and Refresh Packaging

**Files:**
- Modify: `Character/scripts/sync-asset-manifest.test.mjs`
- Modify: `Character/asset-manifest.json`
- Modify: `Character/scripts/sync-asset-manifest.mjs`
- Modify: `Character/src/catalog.test.ts`
- Modify: `Character/src/productionCatalog.test.ts`
- Modify: `Character/scripts/build-xcode-resources.test.mjs`
- Modify: `Character/scripts/production-contract.test.mjs`
- Modify: `DesktopPetTests/CharacterRuntimeAssetSchemeTests.swift`
- Modify: `Character/README.md`
- Delete: `Character/public/motions/arms_hip_hop_dance.vrma`
- Delete: `Character/public/motions/snake_hip_hop_dance.vrma`
- Delete: `Character/public/motions/standing_idle.vrma`
- Delete: `Character/public/motions/talking.vrma`
- Delete: `Character/public/motions/thoughtful_head_nod.vrma`
- Delete: `Character/public/motions/thoughtful_head_shake.vrma`
- Regenerate: `Character/src/catalog.generated.ts`
- Regenerate: `Character/generated/catalog-assets.sh`
- Regenerate: `Character/XcodeCharacterInputs.xcfilelist`
- Regenerate: `Character/XcodeCharacterOutputs.xcfilelist`
- Regenerate: `Character/Embedded/production.html`
- Regenerate: `Character/Embedded/assets/character.js`
- Regenerate: `Character/Embedded/assets/production.css`

**Interfaces:**
- Consumes: migrated callers from Tasks 2 and 3
- Produces: final inventory of 34 production motions and three quarantines
- Produces: exact packaged directories `assets/`, `models/`, `motions-v2/`, and `dances/`

- [ ] **Step 1: Write failing final-inventory and folder-absence tests**

Update actual-manifest expectations to:

```javascript
expect(manifest.motions.filter(
  ({ availability }) => availability === "production",
)).toHaveLength(34);
expect(manifest.motions.filter(
  ({ availability }) => availability === "quarantined",
).map(({ id }) => id)).toEqual([
  "hand_raising",
  "victory",
  "idle_transition",
]);
expect(productionAssetPaths(manifest)).toHaveLength(36);
```

Update catalog tests to expect 34 motions and 33 one-shot IDs. In
`build-xcode-resources.test.mjs`, change the exact directory inventory to:

```javascript
expect(entries).toEqual([
  "assets/",
  "dances/",
  "models/",
  "motions-v2/",
  ...expectedFiles,
].sort());
```

In `production-contract.test.mjs`, import `access` and add:

```javascript
it("does not retain the retired legacy motion source root", async () => {
  await expect(
    access(new URL("public/motions/", root)),
  ).rejects.toMatchObject({ code: "ENOENT" });
});
```

Add the final retired-root validator test to
`sync-asset-manifest.test.mjs`:

```javascript
it("rejects the retired top-level motion root", () => {
  const retiredRoot = validSpecializedManifest();
  retiredRoot.motions[0].path = "motions/legacy.vrma";

  expect(validateManifest(retiredRoot)).toContain(
    "motions[0].path must use motions-v2/ or dances/",
  );
});
```

- [ ] **Step 2: Run final-inventory tests and verify the legacy folder fails**

Run:

```bash
cd Character
npm test -- scripts/sync-asset-manifest.test.mjs src/catalog.test.ts src/productionCatalog.test.ts scripts/build-xcode-resources.test.mjs scripts/production-contract.test.mjs
```

Expected: FAIL because `arms_dance`, `snake_dance`, and
`Character/public/motions/` still exist.

- [ ] **Step 3: Remove legacy manifest records and packaging output**

Delete `arms_dance` and `snake_dance` from `asset-manifest.json`. Remove the
fixed `Character/motions` directory from `renderArtifacts().xcodeOutputs`;
retain `Character/dances` and `Character/motions-v2`.

Now that no manifest record requires the legacy root, add this motion-path
validation after the existing generic path validation:

```javascript
if (
  typeof motion.path === "string" &&
  !motion.path.startsWith("motions-v2/") &&
  !motion.path.startsWith("dances/")
) {
  errors.push(`${name}.path must use motions-v2/ or dances/`);
}
```

Update the production ID literal in `sync-asset-manifest.test.mjs` so it ends
with:

```javascript
"female_dance_i", "female_dance_ii", "female_dance_iii",
"female_dance_iv", "female_dance_v", "male_dance_i", "male_dance_ii",
```

- [ ] **Step 4: Delete every file in the retired folder**

Use `apply_patch` delete hunks for the six explicit binary paths listed in this
task. Verify the directory disappears once its last file is deleted:

```bash
test ! -d Character/public/motions
```

Expected: exit 0.

- [ ] **Step 5: Remove active test and documentation references**

In `CharacterRuntimeAssetSchemeTests.swift`, change the synthetic fixture URL
from `motions/standing_idle.vrma` to
`motions-v2/Standard%20Idle.vrma`. Rename `motionsURL` to `motionsV2URL`,
construct it with `rootURL.appendingPathComponent("motions-v2")`, and set:

```swift
motionURL = motionsV2URL.appendingPathComponent("Standard Idle.vrma")
```

In `build-xcode-resources.test.mjs`, remove old negative assertions for
`motions/snake_hip_hop_dance.vrma` and `motions/talking.vrma`. Retain
quarantine assertions for the three `motions-v2` records.

Change the generic invalid manifest fixture path in
`sync-asset-manifest.test.mjs` from `motions/idle.vrma` to
`motions-v2/Idle.vrma`. Keep the explicit `motions/legacy.vrma` case because it
proves that the retired root is rejected.

Update `Character/README.md`:

- list only `public/models/`, `public/motions-v2/`, and `public/dances/`
- state that shared motions are auditioned on both avatars
- state that female dances are auditioned only on Female and male dances only
  on Male
- state that incompatible audition buttons are disabled
- replace the sole Arms Hip Hop Dance paragraph with equal-weight,
  no-immediate-repeat avatar-specific dancing

- [ ] **Step 6: Regenerate catalog and embedded artifacts**

Run:

```bash
cd Character
npm run sync:assets
npm run sync:embedded
```

Expected: generated catalog/file lists contain seven specialized dances and no
legacy records; embedded JavaScript contains no `arms_dance` or `snake_dance`.

- [ ] **Step 7: Prove active code and assets no longer reference the folder**

Run from the repository root:

```bash
test ! -d Character/public/motions
if rg -n 'public/motions/|arms_dance|snake_dance|arms_hip_hop_dance|snake_hip_hop_dance' Character README.md DesktopPet DesktopPetTests; then
  exit 1
fi
```

Expected: exit 0 with no matches. Historical records under
`docs/superpowers/` are intentionally outside this active-path scan. The
manifest validator's `motions/legacy.vrma` input remains as a negative test and
does not refer to a real source directory.

- [ ] **Step 8: Run the complete character gate**

Run:

```bash
cd Character
npm run check
```

Expected:

- manifest synchronization passes
- 34 production motion assets validate
- all Vitest tests pass
- strict type checking passes
- development and production builds pass
- production verification reports two models and 34 motions
- embedded build is byte-identical

- [ ] **Step 9: Run the changed native asset-scheme test**

Run from the repository root:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath DerivedData \
  -only-testing:DesktopPetTests/CharacterRuntimeAssetSchemeTests \
  CODE_SIGNING_ALLOWED=NO
```

Expected: `CharacterRuntimeAssetSchemeTests` passes with the
`motions-v2/Standard Idle.vrma` fixture.

- [ ] **Step 10: Commit retirement and packaging**

```bash
git add Character DesktopPetTests/CharacterRuntimeAssetSchemeTests.swift
git commit -m "feat: retire shared dance motions"
```

---

### Task 5: Full Native and Repository Verification

**Files:**
- Verify only; modify files only if a failing test exposes a requirement gap.

**Interfaces:**
- Consumes: all completed implementation tasks
- Produces: fresh evidence that character, native, voice, Release build, and generated artifacts agree

- [ ] **Step 1: Inspect the final diff and generated inventory**

Run:

```bash
git status --short
git diff --check 603789f..HEAD
git diff --stat 603789f..HEAD
find Character/public/dances -maxdepth 1 -type f -print | LC_ALL=C sort
```

Expected: exactly seven dance assets are listed; no whitespace errors appear.

- [ ] **Step 2: Run the repository-wide verification gate**

Run:

```bash
./scripts/check
```

Expected:

- all Voice Node tests pass
- all Swift XCTest cases pass
- the Release macOS app builds
- all character Vitest tests pass
- TypeScript type checking and both Vite builds pass
- 34 production VRMA files validate
- production and embedded bundle verification passes

If macOS sandbox policy blocks Swift macro execution, rerun the same command
outside the sandbox with approval; do not substitute a smaller test command.

- [ ] **Step 3: Verify the built Release app contains no retired path**

Run:

```bash
release_character="DerivedData/Build/Products/Release/DesktopPet.app/Contents/Resources/Character"
test -d "$release_character/dances"
test -d "$release_character/motions-v2"
test ! -e "$release_character/motions"
find "$release_character" -mindepth 1 -print | LC_ALL=C sort
```

Expected: the app contains `dances/` and `motions-v2/`, contains no `motions/`,
and lists all seven gender-specific dance files.

- [ ] **Step 4: Confirm the worktree is clean and summarize evidence**

Run:

```bash
git status --short --branch
git log -5 --oneline --decorate
```

Expected: no uncommitted files. Report the exact test totals and build results
from the fresh `./scripts/check` output rather than estimates.
