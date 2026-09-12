# Alive Character Behavior Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make the desktop character feel quietly alive with a seamless standard idle, infrequent ambient gestures, and weighted semantic reactions that cannot stack, chatter, or cross task/turn context.

**Approved specification:** [`docs/superpowers/specs/2026-07-20-alive-character-behavior-design.md`](../specs/2026-07-20-alive-character-behavior-design.md)

**Architecture:** Native Swift emits privacy-safe protocol-v3 snapshots and semantic events with a context epoch. The TypeScript `BehaviorDirector` owns eligibility, clocks, priority, and one active/one pending reaction; a pure selector chooses from policy-owned weighted pools; `AnimationController` owns eager loading, one shared crossfade, and explicit started/completed/cancelled playback lifecycle. A generated asset catalog keeps TypeScript, Vite, Xcode, and bundle verification on one manifest-approved inventory.

**Tech Stack:** Swift 6, XCTest, AppKit/WebKit, TypeScript 6, Vitest 4, Vite 8, Three.js 0.180, `@pixiv/three-vrm` 3.5.5, `@pixiv/three-vrm-animation` 3.5.5, Node.js 20.19+ or 22.12+.

## Global Constraints

- macOS deployment target remains 14.0; no new runtime dependencies.
- Protocol version becomes exactly `3`; Swift and TypeScript continue exact-key validation and canonical unsigned-decimal strings for counters.
- No prompt, response, path, tool argument, approval detail, credential, raw error, or Codex protocol payload crosses the character bridge.
- `Standard Idle` is the normal persistent body animation. Streaming adds only the existing procedural mouth motion.
- Every mapped reaction is a one-shot entered and exited with the one shared `0.25` second crossfade.
- Pointer greeting cooldown is exactly `120_000` ms.
- Ready restlessness requires one continuous eligible interval sampled uniformly from `240_000` through `360_000` ms.
- Long-work thinking requires `25_000` continuous ms of `working && !isStreaming` and gets at most one opportunity per context epoch.
- Ambient reactions never queue. Semantic scheduling retains at most one pending event.
- Semantic pending priority is failure, request, exceptional success, completion. Interruption is a higher-priority control event that cancels without a gesture.
- Reduced Motion suppresses one-shots. `renderPolicy: "suspended"` resets clocks, drops new events, and freezes rather than cancels an in-progress animation.
- Pools with at least three entries exclude their last-started motion. One- and two-entry pools preserve all weights.
- Selection history changes only after playback reports `started`; no retry draw or fallback chain is allowed.
- Manual Dancing remains separate, alternates the existing arms/snake assets, disables ambient gestures, and may be temporarily preempted by semantic reactions.
- `Idle Transition` remains quarantined and absent from production resources.
- All production motions remain eagerly loaded and must be visually accepted on both avatars.

---

## Planned file structure

### New files

- `Character/asset-manifest.json` — canonical avatars and motion facts, including production/quarantined availability.
- `Character/scripts/sync-asset-manifest.mjs` — validate the manifest and render committed TypeScript/Xcode/shell artifacts.
- `Character/scripts/sync-asset-manifest.test.mjs` — generator validation and drift tests.
- `Character/scripts/validate-motion-assets.mjs` — parse every production VRMA and enforce structural invariants.
- `Character/src/catalog.generated.ts` — generated immutable asset definitions; never hand-edit.
- `Character/src/behaviorPolicy.ts` — weighted pools and semantic priority only.
- `Character/src/weightedMotionSelector.ts` — pure weighted draw with the approved repeat rule.
- `Character/src/weightedMotionSelector.test.ts` — deterministic boundary and repeat-rule tests.

### Existing files with focused changes

- `Character/src/catalog.ts` — public typed catalog API over generated data.
- `Character/src/protocol.ts` — exact protocol-v3 parser/types.
- `Character/src/animationController.ts` — one-shot lifecycle callbacks and real cancellation.
- `Character/src/behaviorDirector.ts` — eligibility, clocks, two scheduling classes, one pending semantic event.
- `Character/src/vrmBehaviorApplicator.ts` — procedural face/gaze plus playback lifecycle forwarding; no panel-side logic.
- `Character/src/productionCharacterRuntime.ts` — inject clock/random and wire cancellation.
- `Character/src/characterRuntime.ts` — preserve protocol ordering and suspended-event behavior.
- `Character/src/production.ts` — protocol-v3 ready handshake and smaller renderer callback surface.
- `Character/src/main.ts` — developer audition buttons use the lifecycle-aware controller API.
- `Character/vite.production.config.ts` — copy only manifest-approved public assets.
- `Character/scripts/build-xcode-resources.sh` — consume generated exact inventory without Node at Xcode build time.
- `Character/scripts/verify-production-build.mjs` — derive expected catalog assets from the manifest.
- `Character/XcodeCharacterInputs.xcfilelist`, `Character/XcodeCharacterOutputs.xcfilelist` — generated exact build dependencies and products.
- Existing TypeScript tests beside each changed module — replace old six-motion/protocol-v2 expectations.
- `DesktopPet/Character/CharacterProtocol.swift` — protocol-v3 wire model and fixed semantic transport priority.
- `DesktopPet/Character/CharacterStateAdapter.swift` — context epochs, bounded dedupe, ordinary completion, explicit exceptional-success entry point.
- `DesktopPet/Character/CharacterCommandQueue.swift` — epoch-aware event retention and kind-based coalescing.
- `DesktopPet/Character/CharacterCoordinator.swift` — remove dead panel-side and celebration persistence wiring.
- `DesktopPet/Character/CharacterPreferences.swift` — stop encoding celebration timing while tolerating old stored extra keys.
- Corresponding `DesktopPetTests` files — protocol, adapter, queue, preferences, interaction, and host expectations.
- `README.md`, `Character/README.md` — describe the final behavior and asset workflow.
- `Character/Embedded/**` — regenerated production renderer artifacts after all TypeScript behavior changes.

---

### Task 1: Canonical asset manifest and typed catalog

**Files:**
- Create: `Character/asset-manifest.json`
- Create: `Character/scripts/sync-asset-manifest.mjs`
- Create: `Character/scripts/sync-asset-manifest.test.mjs`
- Create: `Character/src/catalog.generated.ts`
- Modify: `Character/src/catalog.ts`
- Modify: `Character/src/catalog.test.ts`
- Modify: `Character/src/productionCatalog.test.ts`
- Modify: `Character/src/assetRepository.test.ts`
- Modify: `Character/package.json`

**Interfaces:**
- Produces: `AVATARS`, `MOTIONS`, `QUARANTINED_MOTIONS`, `AvatarId`, `MotionId`, `OneShotMotionId`, `PersistentMotionId`, `PERSISTENT_MOTION_ID`, `ONE_SHOT_MOTION_IDS`, `avatarDefinition()`, `motionDefinition()`, and `persistentMotionFor()` from `Character/src/catalog.ts`.
- Produces: `loadManifest()`, `validateManifest()`, and `renderCatalog()` from `Character/scripts/sync-asset-manifest.mjs` for Task 2.
- Constraint: internal IDs `standing_idle`, `nod`, and `head_shake` remain stable while their labels/paths change to the new files.

- [ ] **Step 1: Write manifest validation and catalog tests that fail against the six-motion catalog**

Add this shape to `Character/scripts/sync-asset-manifest.test.mjs`:

```js
import { describe, expect, it } from "vitest";
import manifest from "../asset-manifest.json" with { type: "json" };
import { renderCatalog, validateManifest } from "./sync-asset-manifest.mjs";

const productionIds = [
  "standing_idle", "standing_greeting", "quick_formal_bow", "thankful",
  "weight_shift", "neck_stretching", "looking_down", "look_around",
  "shoulder_rubbing", "happy", "looking_behind", "listening_to_music",
  "texting", "bashful", "thinking", "excited", "hand_raising",
  "acknowledging", "nod", "head_nod_yes", "lengthy_head_nod",
  "relieved_sigh", "head_shake", "shaking_head_no", "reacting", "pouting",
  "fist_pump", "clapping", "victory", "arms_dance", "snake_dance",
];

describe("asset manifest", () => {
  it("contains one persistent idle, thirty one production motions, and one quarantine", () => {
    expect(validateManifest(manifest)).toEqual([]);
    expect(manifest.motions.filter(({ availability }) => availability === "production")
      .map(({ id }) => id)).toEqual(productionIds);
    expect(manifest.motions.filter(({ availability }) => availability === "quarantined")
      .map(({ id }) => id)).toEqual(["idle_transition"]);
    expect(manifest.motions.filter(({ role, availability }) =>
      role === "persistent" && availability === "production"
    ).map(({ id }) => id)).toEqual(["standing_idle"]);
  });

  it("renders a stable const catalog", () => {
    expect(renderCatalog(manifest)).toContain("export const GENERATED_MOTIONS");
    expect(renderCatalog(manifest)).toContain('id: "standing_idle"');
    expect(renderCatalog(manifest)).toContain('id: "idle_transition"');
  });
});
```

Replace the exact six-motion assertions in both catalog tests with assertions for:

```ts
expect(AVATARS.map(({ id }) => id)).toEqual(["female", "male"]);
expect(MOTIONS).toHaveLength(31);
expect(MOTIONS[0]).toEqual({
  id: "standing_idle",
  label: "Standard Idle",
  path: "motions-v2/Standard Idle.vrma",
  role: "persistent",
  loop: "repeat",
});
expect(QUARANTINED_MOTIONS.map(({ id }) => id)).toEqual(["idle_transition"]);
expect(PERSISTENT_MOTION_ID).toBe("standing_idle");
expect(ONE_SHOT_MOTION_IDS).toHaveLength(30);
expect(persistentMotionFor("talking")).toBe("standing_idle");
```

- [ ] **Step 2: Run the focused tests and verify the new modules/catalog fail**

Run:

```bash
cd Character
npm test -- scripts/sync-asset-manifest.test.mjs src/catalog.test.ts src/productionCatalog.test.ts
```

Expected: FAIL because `asset-manifest.json`, the sync module, and the 31-motion catalog do not exist.

- [ ] **Step 3: Add the exact manifest inventory**

Create `Character/asset-manifest.json` with these two avatars and exact motion records. Every record includes `id`, `label`, `path`, `role`, `loop`, and `availability`.

```json
{
  "avatars": [
    { "id": "female", "label": "Female", "path": "models/female.vrm" },
    { "id": "male", "label": "Male", "path": "models/male.vrm" }
  ],
  "motions": [
    { "id": "standing_idle", "label": "Standard Idle", "path": "motions-v2/Standard Idle.vrma", "role": "persistent", "loop": "repeat", "availability": "production" },
    { "id": "standing_greeting", "label": "Standing Greeting", "path": "motions-v2/Standing Greeting.vrma", "role": "oneShot", "loop": "once", "availability": "production" },
    { "id": "quick_formal_bow", "label": "Quick Formal Bow", "path": "motions-v2/Quick Formal Bow.vrma", "role": "oneShot", "loop": "once", "availability": "production" },
    { "id": "thankful", "label": "Thankful", "path": "motions-v2/Thankful.vrma", "role": "oneShot", "loop": "once", "availability": "production" },
    { "id": "weight_shift", "label": "Weight Shift", "path": "motions-v2/Weight Shift.vrma", "role": "oneShot", "loop": "once", "availability": "production" },
    { "id": "neck_stretching", "label": "Neck Stretching", "path": "motions-v2/Neck Stretching.vrma", "role": "oneShot", "loop": "once", "availability": "production" },
    { "id": "looking_down", "label": "Looking Down", "path": "motions-v2/Looking Down.vrma", "role": "oneShot", "loop": "once", "availability": "production" },
    { "id": "look_around", "label": "Look Around", "path": "motions-v2/Look Around.vrma", "role": "oneShot", "loop": "once", "availability": "production" },
    { "id": "shoulder_rubbing", "label": "Shoulder Rubbing", "path": "motions-v2/Shoulder Rubbing.vrma", "role": "oneShot", "loop": "once", "availability": "production" },
    { "id": "happy", "label": "Happy", "path": "motions-v2/Happy.vrma", "role": "oneShot", "loop": "once", "availability": "production" },
    { "id": "looking_behind", "label": "Looking Behind", "path": "motions-v2/Looking Behind.vrma", "role": "oneShot", "loop": "once", "availability": "production" },
    { "id": "listening_to_music", "label": "Listening To Music", "path": "motions-v2/Listening To Music.vrma", "role": "oneShot", "loop": "once", "availability": "production" },
    { "id": "texting", "label": "Texting", "path": "motions-v2/Texting.vrma", "role": "oneShot", "loop": "once", "availability": "production" },
    { "id": "bashful", "label": "Bashful", "path": "motions-v2/Bashful.vrma", "role": "oneShot", "loop": "once", "availability": "production" },
    { "id": "thinking", "label": "Thinking", "path": "motions-v2/Thinking.vrma", "role": "oneShot", "loop": "once", "availability": "production" },
    { "id": "excited", "label": "Excited", "path": "motions-v2/Excited.vrma", "role": "oneShot", "loop": "once", "availability": "production" },
    { "id": "hand_raising", "label": "Hand Raising", "path": "motions-v2/Hand Raising.vrma", "role": "oneShot", "loop": "once", "availability": "production" },
    { "id": "acknowledging", "label": "Acknowledging", "path": "motions-v2/Acknowledging.vrma", "role": "oneShot", "loop": "once", "availability": "production" },
    { "id": "nod", "label": "Thoughtful Head Nod", "path": "motions-v2/Thoughtful Head Nod.vrma", "role": "oneShot", "loop": "once", "availability": "production" },
    { "id": "head_nod_yes", "label": "Head Nod Yes", "path": "motions-v2/Head Nod Yes.vrma", "role": "oneShot", "loop": "once", "availability": "production" },
    { "id": "lengthy_head_nod", "label": "Lengthy Head Nod", "path": "motions-v2/Lengthy Head Nod.vrma", "role": "oneShot", "loop": "once", "availability": "production" },
    { "id": "relieved_sigh", "label": "Relieved Sigh", "path": "motions-v2/Relieved Sigh.vrma", "role": "oneShot", "loop": "once", "availability": "production" },
    { "id": "head_shake", "label": "Thoughtful Head Shake", "path": "motions-v2/Thoughtful Head Shake.vrma", "role": "oneShot", "loop": "once", "availability": "production" },
    { "id": "shaking_head_no", "label": "Shaking Head No", "path": "motions-v2/Shaking Head No.vrma", "role": "oneShot", "loop": "once", "availability": "production" },
    { "id": "reacting", "label": "Reacting", "path": "motions-v2/Reacting.vrma", "role": "oneShot", "loop": "once", "availability": "production" },
    { "id": "pouting", "label": "Pouting", "path": "motions-v2/Pouting.vrma", "role": "oneShot", "loop": "once", "availability": "production" },
    { "id": "fist_pump", "label": "Fist Pump", "path": "motions-v2/Fist Pump.vrma", "role": "oneShot", "loop": "once", "availability": "production" },
    { "id": "clapping", "label": "Clapping", "path": "motions-v2/Clapping.vrma", "role": "oneShot", "loop": "once", "availability": "production" },
    { "id": "victory", "label": "Victory", "path": "motions-v2/Victory.vrma", "role": "oneShot", "loop": "once", "availability": "production" },
    { "id": "arms_dance", "label": "Arms Hip Hop Dance", "path": "motions/arms_hip_hop_dance.vrma", "role": "oneShot", "loop": "once", "availability": "production" },
    { "id": "snake_dance", "label": "Snake Hip Hop Dance", "path": "motions/snake_hip_hop_dance.vrma", "role": "oneShot", "loop": "once", "availability": "production" },
    { "id": "idle_transition", "label": "Idle Transition", "path": "motions-v2/Idle Transition.vrma", "role": "oneShot", "loop": "once", "availability": "quarantined" }
  ]
}
```

- [ ] **Step 4: Implement deterministic manifest validation and catalog generation**

`validateManifest()` must return concrete error strings for duplicate IDs/paths, unknown keys, invalid role/loop pairs, nonproduction persistent motions, and any production persistent set other than exactly `standing_idle`. IDs must match `^[a-z][a-z0-9_]*$`. Paths must be relative, contain only ASCII letters, digits, spaces, `_`, `-`, `.`, and `/`, and contain neither an empty segment nor `.`/`..` segments; this makes the generated sourced shell file non-executable data. `loadManifest()` additionally checks that every declared source file exists and is a regular nonsymlink file. `renderCatalog()` must render object literals, not import JSON at runtime.

Use this public structure in `Character/src/catalog.ts`:

```ts
import {
  GENERATED_AVATARS,
  GENERATED_MOTIONS,
  GENERATED_QUARANTINED_MOTIONS,
} from "./catalog.generated";

export const AVATARS = GENERATED_AVATARS;
export const MOTIONS = GENERATED_MOTIONS;
export const QUARANTINED_MOTIONS = GENERATED_QUARANTINED_MOTIONS;

export type AvatarId = (typeof AVATARS)[number]["id"];
type MotionDefinition = (typeof MOTIONS)[number];
export type MotionId = MotionDefinition["id"];
export type PersistentMotionId = Extract<MotionDefinition, { role: "persistent" }>["id"];
export type OneShotMotionId = Extract<MotionDefinition, { role: "oneShot" }>["id"];

export const PERSISTENT_MOTION_ID: PersistentMotionId = "standing_idle";
export const ONE_SHOT_MOTION_IDS = MOTIONS
  .filter((motion): motion is Extract<MotionDefinition, { role: "oneShot" }> =>
    motion.role === "oneShot"
  )
  .map(({ id }) => id);

export function persistentMotionFor(
  _id: "standing_idle" | "talking",
): PersistentMotionId {
  return PERSISTENT_MOTION_ID;
}
```

The generator CLI accepts no argument to rewrite generated files and `--check` to compare rendered content without writing. Add:

```json
"sync:assets": "node scripts/sync-asset-manifest.mjs",
"check:asset-sync": "node scripts/sync-asset-manifest.mjs --check"
```

to `Character/package.json`.

- [ ] **Step 5: Generate the catalog and run catalog/repository tests**

Run:

```bash
cd Character
npm run sync:assets
npm test -- scripts/sync-asset-manifest.test.mjs src/catalog.test.ts src/productionCatalog.test.ts src/assetRepository.test.ts
npm run typecheck
```

Expected: all focused tests PASS; typecheck PASS; generated catalog contains 31 production motions and one quarantine.

- [ ] **Step 6: Commit the manifest and catalog boundary**

```bash
git add Character/asset-manifest.json Character/scripts/sync-asset-manifest.mjs Character/scripts/sync-asset-manifest.test.mjs Character/src/catalog.generated.ts Character/src/catalog.ts Character/src/catalog.test.ts Character/src/productionCatalog.test.ts Character/src/assetRepository.test.ts Character/package.json
git commit -m "feat: add canonical character asset manifest"
```

---

### Task 2: Exact asset packaging and structural VRMA validation

**Files:**
- Create: `Character/generated/catalog-assets.sh`
- Create: `Character/scripts/validate-motion-assets.mjs`
- Modify: `Character/scripts/sync-asset-manifest.mjs`
- Modify: `Character/scripts/sync-asset-manifest.test.mjs`
- Modify: `Character/vite.production.config.ts`
- Modify: `Character/scripts/build-xcode-resources.sh`
- Modify: `Character/scripts/build-xcode-resources.test.mjs`
- Modify: `Character/scripts/verify-production-build.mjs`
- Modify: `Character/scripts/verify-production-build.test.mjs`
- Modify: `Character/XcodeCharacterInputs.xcfilelist`
- Modify: `Character/XcodeCharacterOutputs.xcfilelist`
- Modify: `Character/package.json`

**Interfaces:**
- Consumes: validated manifest functions from Task 1.
- Produces: committed shell/Xcode lists whose manifest hash is checked before Xcode staging.
- Produces: `productionAssetPaths(manifest): string[]`, ordered as avatars then production motions.
- Production asset count: 2 avatars and 31 motions; `Idle Transition`, five `dances/Dance *.vrma`, obsolete old idle/talking/nod/shake files, and `.DS_Store` are not copied.

- [ ] **Step 1: Add failing generator, staging, verifier, and structural validation assertions**

Extend the sync test with:

```js
const artifacts = renderArtifacts(manifest, "fixture-hash");
expect(artifacts.catalogAssetsShell).toContain("manifest_sha256='fixture-hash'");
expect(artifacts.xcodeInputs).toContain(
  "$(SRCROOT)/Character/public/motions-v2/Standard Idle.vrma",
);
expect(artifacts.xcodeOutputs).not.toContain("Idle Transition.vrma");
expect(productionAssetPaths(manifest)).toHaveLength(33);
```

Change the Xcode staging test to derive expected files from `productionAssetPaths()` and assert that `motions-v2/Idle Transition.vrma`, `dances/Dance A.vrma`, and `motions/talking.vrma` are absent. Change verifier expectations to:

```js
expect(result).toEqual({ files: 36, models: 2, motions: 31 });
```

- [ ] **Step 2: Run the focused packaging tests and verify failure**

Run:

```bash
cd Character
npm test -- scripts/sync-asset-manifest.test.mjs scripts/build-xcode-resources.test.mjs scripts/verify-production-build.test.mjs
npm run check:production
```

Expected: FAIL because generated packaging artifacts do not exist and Vite still copies the entire public tree.

- [ ] **Step 3: Generate exact shell and Xcode artifacts**

Extend `sync-asset-manifest.mjs` so one invocation writes all four committed products:

```js
export function productionAssetPaths(manifest) {
  return [
    ...manifest.avatars.map(({ path }) => path),
    ...manifest.motions
      .filter(({ availability }) => availability === "production")
      .map(({ path }) => path),
  ];
}

export function renderArtifacts(manifest, manifestSha256) {
  const assets = productionAssetPaths(manifest);
  return {
    catalog,
    catalogAssetsShell: [
      `manifest_sha256='${manifestSha256}'`,
      "catalog_files=(",
      ...assets.map((path) => `  ${JSON.stringify(path)}`),
      ")",
      "",
    ].join("\n"),
    xcodeInputs: [
      "$(SRCROOT)/Character/scripts/build-xcode-resources.sh",
      "$(SRCROOT)/Character/asset-manifest.json",
      "$(SRCROOT)/Character/generated/catalog-assets.sh",
      "$(SRCROOT)/Character/Embedded/production.html",
      "$(SRCROOT)/Character/Embedded/assets/character.js",
      "$(SRCROOT)/Character/Embedded/assets/production.css",
      ...assets.map((path) => `$(SRCROOT)/Character/public/${path}`),
      "",
    ].join("\n"),
    xcodeOutputs: [
      "$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/Character",
      "$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/Character/assets",
      "$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/Character/models",
      "$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/Character/motions",
      "$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/Character/motions-v2",
      "$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/Character/production.html",
      "$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/Character/assets/character.js",
      "$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/Character/assets/production.css",
      ...assets.map((path) =>
        `$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/Character/${path}`
      ),
      "",
    ].join("\n"),
  };
}
```

In `build-xcode-resources.sh`, source only the committed generated shell file, compare its hash with `/usr/bin/shasum -a 256 Character/asset-manifest.json`, construct expected directories from each asset path, and retain all current symlink, copy, `cmp`, exact-inventory, and unsafe-destination checks.

- [ ] **Step 4: Copy only approved assets in Vite and derive verifier expectations from the manifest**

Set `publicDir: false` and `copyPublicDir: false` in `vite.production.config.ts`. Add a local Vite plugin that uses `productionAssetPaths()` and, in `writeBundle`, creates each parent directory and `copyFile()`s exactly that path from `Character/public` into `dist-production`.

In `verify-production-build.mjs`, replace `EXPECTED_MODELS` and `EXPECTED_MOTIONS` with:

```js
const manifest = JSON.parse(
  await readFile(new URL("../asset-manifest.json", import.meta.url), "utf8"),
);
const EXPECTED_MODELS = manifest.avatars.map(({ path }) => path);
const EXPECTED_MOTIONS = manifest.motions
  .filter(({ availability }) => availability === "production")
  .map(({ path }) => path);
```

Count motions with `EXPECTED_MOTIONS.includes(path)`, not with a single directory prefix, because approved motions live in both `motions/` and `motions-v2/`.

- [ ] **Step 5: Add actual VRMA parsing validation**

Create `validate-motion-assets.mjs` using `GLTFLoader` plus `VRMAnimationLoaderPlugin`. For every production motion path, read the GLB as an exact `ArrayBuffer`, call `loader.parseAsync()`, and enforce:

```js
import assert from "node:assert/strict";

const animations = gltf.userData.vrmAnimations;
assert(Array.isArray(animations) && animations.length === 1, `${path}: expected one VRMA`);
const animation = animations[0];
assert(Number.isFinite(animation.duration) && animation.duration > 0, `${path}: bad duration`);
assert(
  animation.humanoidTracks.translation.size + animation.humanoidTracks.rotation.size > 0,
  `${path}: empty humanoid tracks`,
);
assert(animation.expressionTracks.preset.size === 0, `${path}: preset expressions forbidden`);
assert(animation.expressionTracks.custom.size === 0, `${path}: custom expressions forbidden`);
assert(animation.lookAtTrack === null, `${path}: look-at track forbidden`);
```

Add scripts:

```json
"validate:motions": "node scripts/validate-motion-assets.mjs",
"check:assets": "npm run check:asset-sync && npm run validate:motions"
```

and prepend `npm run check:assets` to the existing `check` command.

- [ ] **Step 6: Generate artifacts and run the complete asset/build gate**

Run:

```bash
cd Character
npm run sync:assets
npm run check:assets
npm test -- scripts/build-xcode-resources.test.mjs scripts/verify-production-build.test.mjs
npm run check:production
```

Expected: PASS; validation reports 31 production motions; production output reports 36 files, 2 models, and 31 motions; no quarantine or unlisted public file is present.

- [ ] **Step 7: Commit the exact asset pipeline**

```bash
git add Character/generated/catalog-assets.sh Character/scripts/validate-motion-assets.mjs Character/scripts/sync-asset-manifest.mjs Character/scripts/sync-asset-manifest.test.mjs Character/vite.production.config.ts Character/scripts/build-xcode-resources.sh Character/scripts/build-xcode-resources.test.mjs Character/scripts/verify-production-build.mjs Character/scripts/verify-production-build.test.mjs Character/XcodeCharacterInputs.xcfilelist Character/XcodeCharacterOutputs.xcfilelist Character/package.json
git commit -m "build: package manifest-approved character assets"
```

---

### Task 3: Pure weighted motion policy and selector

**Files:**
- Create: `Character/src/behaviorPolicy.ts`
- Create: `Character/src/weightedMotionSelector.ts`
- Create: `Character/src/weightedMotionSelector.test.ts`

**Interfaces:**
- Produces: `MotionPoolId`, `WeightedMotion`, `MOTION_POOLS`, `SEMANTIC_EVENT_POOL`, and `semanticPriority()`.
- Produces: `selectWeightedMotion(pool, lastStarted, random): OneShotMotionId`.
- Consumes: `OneShotMotionId` from Task 1.

- [ ] **Step 1: Write deterministic failing selector tests**

Create `weightedMotionSelector.test.ts`:

```ts
import { describe, expect, it } from "vitest";
import { MOTION_POOLS } from "./behaviorPolicy";
import { selectWeightedMotion } from "./weightedMotionSelector";

describe("selectWeightedMotion", () => {
  it.each([
    [0, "standing_greeting"],
    [5 / 9, "quick_formal_bow"],
    [8 / 9, "thankful"],
  ] as const)("maps pointer boundary %s to %s", (random, expected) => {
    expect(selectWeightedMotion(MOTION_POOLS.pointerEntry, null, () => random))
      .toBe(expected);
  });

  it("filters the last-started motion only for pools of at least three", () => {
    expect(selectWeightedMotion(
      MOTION_POOLS.pointerEntry,
      "standing_greeting",
      () => 0,
    )).toBe("quick_formal_bow");
    expect(selectWeightedMotion(MOTION_POOLS.longWork, "thinking", () => 0))
      .toBe("thinking");
  });

  it.each([-0.1, 1, Number.NaN])("rejects invalid random value %s", (value) => {
    expect(() => selectWeightedMotion(MOTION_POOLS.completion, null, () => value))
      .toThrow("random");
  });
});
```

- [ ] **Step 2: Run the selector test and verify missing-module failure**

Run:

```bash
cd Character
npm test -- src/weightedMotionSelector.test.ts
```

Expected: FAIL because `behaviorPolicy.ts` and `weightedMotionSelector.ts` do not exist.

- [ ] **Step 3: Define the approved pools and fixed semantic priority**

Create `behaviorPolicy.ts` with this exact policy:

```ts
import type { OneShotMotionId } from "./catalog";

export interface WeightedMotion {
  motion: OneShotMotionId;
  weight: number;
}

export const MOTION_POOLS = {
  pointerEntry: [
    { motion: "standing_greeting", weight: 5 },
    { motion: "quick_formal_bow", weight: 3 },
    { motion: "thankful", weight: 1 },
  ],
  restlessness: [
    { motion: "weight_shift", weight: 10 },
    { motion: "neck_stretching", weight: 4 },
    { motion: "looking_down", weight: 3 },
    { motion: "look_around", weight: 3 },
    { motion: "shoulder_rubbing", weight: 3 },
    { motion: "happy", weight: 2 },
    { motion: "looking_behind", weight: 1 },
    { motion: "listening_to_music", weight: 1 },
    { motion: "texting", weight: 1 },
    { motion: "bashful", weight: 1 },
  ],
  longWork: [
    { motion: "thinking", weight: 8 },
    { motion: "excited", weight: 1 },
  ],
  request: [{ motion: "hand_raising", weight: 1 }],
  completion: [
    { motion: "acknowledging", weight: 8 },
    { motion: "nod", weight: 4 },
    { motion: "head_nod_yes", weight: 4 },
    { motion: "lengthy_head_nod", weight: 2 },
    { motion: "relieved_sigh", weight: 2 },
  ],
  failure: [
    { motion: "head_shake", weight: 8 },
    { motion: "shaking_head_no", weight: 4 },
    { motion: "reacting", weight: 2 },
    { motion: "pouting", weight: 1 },
  ],
  exceptionalSuccess: [
    { motion: "fist_pump", weight: 6 },
    { motion: "clapping", weight: 2 },
    { motion: "victory", weight: 1 },
  ],
} as const satisfies Record<string, readonly WeightedMotion[]>;

export type MotionPoolId = keyof typeof MOTION_POOLS;

export type SemanticEventKind =
  | "turnCompleted" | "turnFailed" | "turnInterrupted"
  | "requestArrived" | "exceptionalSuccess";

export const SEMANTIC_EVENT_POOL = {
  requestArrived: "request",
  turnCompleted: "completion",
  turnFailed: "failure",
  exceptionalSuccess: "exceptionalSuccess",
} as const;

export function semanticPriority(kind: SemanticEventKind): number {
  switch (kind) {
    case "turnInterrupted": return 5;
    case "turnFailed": return 4;
    case "requestArrived": return 3;
    case "exceptionalSuccess": return 2;
    case "turnCompleted": return 1;
  }
}
```

- [ ] **Step 4: Implement one-draw weighted selection**

Create `weightedMotionSelector.ts`:

```ts
import type { OneShotMotionId } from "./catalog";
import type { WeightedMotion } from "./behaviorPolicy";

export function selectWeightedMotion(
  pool: readonly WeightedMotion[],
  lastStarted: OneShotMotionId | null,
  random: () => number,
): OneShotMotionId {
  if (pool.length === 0 || pool.some(({ weight }) => !Number.isFinite(weight) || weight <= 0)) {
    throw new Error("Motion pool must contain positive finite weights");
  }
  const alternatives = pool.length >= 3 && lastStarted !== null
    ? pool.filter(({ motion }) => motion !== lastStarted)
    : [];
  const candidates = alternatives.length > 0 ? alternatives : pool;
  const sample = random();
  if (!Number.isFinite(sample) || sample < 0 || sample >= 1) {
    throw new Error("Weighted selector random value must be in [0, 1)");
  }
  const total = candidates.reduce((sum, { weight }) => sum + weight, 0);
  let cursor = sample * total;
  for (const candidate of candidates) {
    if (cursor < candidate.weight) return candidate.motion;
    cursor -= candidate.weight;
  }
  return candidates[candidates.length - 1]!.motion;
}
```

- [ ] **Step 5: Run selector tests and typecheck**

Run:

```bash
cd Character
npm test -- src/weightedMotionSelector.test.ts
npm run typecheck
```

Expected: PASS; TypeScript confirms every pool ID resolves to a production one-shot.

- [ ] **Step 6: Commit the pure behavior policy**

```bash
git add Character/src/behaviorPolicy.ts Character/src/weightedMotionSelector.ts Character/src/weightedMotionSelector.test.ts
git commit -m "feat: add weighted character motion policy"
```

---

### Task 4: Playback start/completion/cancellation lifecycle

**Files:**
- Modify: `Character/src/animationController.ts`
- Modify: `Character/src/animationController.test.ts`
- Modify: `Character/src/characterBehaviorIntegration.test.ts`
- Modify: `Character/src/main.ts`

**Interfaces:**
- Produces: `OneShotLifecycle` with `started()`, `completed()`, and `cancelled()`.
- Changes: `requestMotion(id, lifecycle?)` returns `boolean`; lifecycle is accepted only for one-shots.
- Produces: `cancelOneShot(): void`, which cancels active and queued one-shot work and requests the current persistent motion.
- Invariant: each accepted one-shot receives exactly one terminal callback (`completed` or `cancelled`), and `started` fires only when its transition actually begins.

- [ ] **Step 1: Add failing controller lifecycle tests**

Add focused tests to `animationController.test.ts` using the existing harness:

```ts
it("reports actual one-shot start and completion exactly once", async () => {
  const harness = createHarness();
  harness.durations.set("acknowledging", 0.5);
  await harness.controller.initialize("female");
  const lifecycle = {
    started: vi.fn(), completed: vi.fn(), cancelled: vi.fn(),
  };
  expect(harness.controller.requestMotion("acknowledging", lifecycle)).toBe(true);
  expect(lifecycle.started).toHaveBeenCalledOnce();
  const action = harness.mixers[0]!.existingAction(harness.clips.get("acknowledging")!)!;
  harness.mixers[0]!.dispatchEvent({ type: "finished", action, direction: 1 });
  harness.controller.update(0);
  expect(lifecycle.completed).toHaveBeenCalledOnce();
  expect(lifecycle.cancelled).not.toHaveBeenCalled();
});

it("cancels active and not-yet-started one-shots without completing them", async () => {
  const harness = createHarness();
  await harness.controller.initialize("female");
  const first = lifecycleSpy();
  const pending = lifecycleSpy();
  harness.controller.requestMotion("acknowledging", first);
  harness.controller.requestMotion("head_shake", pending);
  harness.controller.cancelOneShot();
  expect(first.cancelled).toHaveBeenCalledOnce();
  expect(pending.cancelled).toHaveBeenCalledOnce();
  expect(first.completed).not.toHaveBeenCalled();
  expect(pending.started).not.toHaveBeenCalled();
});
```

Also cover avatar replacement, duplicate motion requests, disposal, and obsolete mixer `finished` events with the same exactly-once assertions.

- [ ] **Step 2: Run the controller test and verify lifecycle API failure**

Run:

```bash
cd Character
npm test -- src/animationController.test.ts
```

Expected: FAIL because `requestMotion` returns `void`, accepts only an `onFinished` function, and cancellation is absent.

- [ ] **Step 3: Replace `onFinished` storage with explicit lifecycle state**

Use these types in `animationController.ts`:

```ts
export interface OneShotLifecycle {
  started(): void;
  completed(): void;
  cancelled(): void;
}

interface MotionRequest {
  id: MotionId;
  lifecycle?: OneShotLifecycle;
}

interface ActiveOneShot {
  action: AnimationAction;
  generation: number;
  returnTo: PersistentMotionId;
  lifecycle: OneShotLifecycle;
  started: boolean;
}

interface QueuedReturn {
  generation: number;
  motion: PersistentMotionId;
  lifecycle: OneShotLifecycle;
}
```

Make `requestMotion()` return `false` when disposed, uninitialized, an invalid lifecycle/role combination is supplied, or the same one-shot is already current/pending; a duplicate must leave the existing lifecycle untouched. When replacing a different `pendingRequest`, call the replaced pending lifecycle's `cancelled()`. In `startTransition()`, after `target.play()` and state update, set `started = true` and call `lifecycle.started()` for a one-shot.

When the mixer finishes the active one-shot, retain its lifecycle in `QueuedReturn`; after requesting the persistent transition, call `completed()` once. Any generation invalidation calls `cancelled()` once and clears the stored lifecycle before stale callbacks can observe it.

- [ ] **Step 4: Implement production cancellation**

Add:

```ts
public cancelOneShot(): void {
  if (this.disposed) return;
  this.playbackGeneration += 1;
  const lifecycles = new Set<OneShotLifecycle>();
  if (this.pendingRequest?.lifecycle !== undefined) {
    lifecycles.add(this.pendingRequest.lifecycle);
  }
  if (this.queuedReturn !== null) lifecycles.add(this.queuedReturn.lifecycle);
  if (this.oneShot !== null) lifecycles.add(this.oneShot.lifecycle);
  this.pendingRequest = null;
  this.queuedReturn = null;
  this.oneShot = null;
  for (const lifecycle of lifecycles) lifecycle.cancelled();
  this.transitionToPersistentAfterCancellation();
}
```

`transitionToPersistentAfterCancellation()` must stop the abandoned fade source, treat the current fade target as the outgoing action, and begin the same 250 ms crossfade back to `persistentMotion`; it must not wait for the cancelled clip to finish. Factor a private `cancelOutstandingOneShots()` helper around the `Set<OneShotLifecycle>` pattern so avatar replacement and disposal cannot double-notify. Add this exact test helper beside the new tests:

```ts
function lifecycleSpy(): OneShotLifecycle {
  return { started: vi.fn(), completed: vi.fn(), cancelled: vi.fn() };
}
```

Update the developer page so persistent buttons call `requestMotion(id)` and one-shot buttons call `requestMotion(id, AUDITION_LIFECYCLE)`, defined once as:

```ts
const AUDITION_LIFECYCLE: OneShotLifecycle = {
  started: () => undefined,
  completed: () => undefined,
  cancelled: () => undefined,
};
```

- [ ] **Step 5: Run playback and integration tests**

Run:

```bash
cd Character
npm test -- src/animationController.test.ts src/characterBehaviorIntegration.test.ts src/playbackHardening.test.ts
npm run typecheck
```

Expected: PASS; start/completion/cancellation are generation-safe and the existing 250 ms crossfade remains the only transition duration.

- [ ] **Step 6: Commit playback lifecycle support**

```bash
git add Character/src/animationController.ts Character/src/animationController.test.ts Character/src/characterBehaviorIntegration.test.ts Character/src/main.ts
git commit -m "feat: report character reaction playback lifecycle"
```

---

### Task 5: Protocol v3, native context epochs, and honest completion semantics

**Files:**
- Modify: `Character/src/protocol.ts`
- Modify: `Character/src/protocol.test.ts`
- Modify: `Character/src/characterRuntime.ts`
- Modify: `Character/src/characterRuntime.test.ts`
- Modify: `Character/src/behaviorDirector.ts`
- Modify: `Character/src/behaviorDirector.test.ts`
- Modify: `Character/src/characterBehaviorIntegration.test.ts`
- Modify: `Character/src/production.ts`
- Modify: `DesktopPet/Character/CharacterProtocol.swift`
- Modify: `DesktopPet/Character/CharacterStateAdapter.swift`
- Modify: `DesktopPet/Character/CharacterCommandQueue.swift`
- Modify: `DesktopPet/Character/CharacterCoordinator.swift`
- Modify: `DesktopPet/Character/CharacterPreferences.swift`
- Modify: `DesktopPetTests/CharacterProtocolTests.swift`
- Modify: `DesktopPetTests/CharacterStateAdapterTests.swift`
- Modify: `DesktopPetTests/CharacterCommandQueueTests.swift`
- Modify: `DesktopPetTests/CharacterPreferencesTests.swift`
- Modify: `DesktopPetTests/CharacterInteractionTests.swift`
- Modify: `DesktopPetTests/CharacterWebViewHostTests.swift`
- Modify: `DesktopPetTests/CharacterRuntimeHostedTests.swift`

**Interfaces:**
- Snapshot exact keys: `protocolVersion`, `revision`, `contextEpoch`, `mode`, `isStreaming`, `hasActiveTool`, `reducedMotion`, `renderPolicy`, `avatar`, `scale`, `dancing`.
- Event exact keys: `protocolVersion`, `sequence`, `contextEpoch`, `kind`.
- Event kinds: `turnCompleted`, `turnFailed`, `turnInterrupted`, `requestArrived`, `exceptionalSuccess`.
- Native produces: `CharacterStateAdapter.exceptionalSuccess()` with no automatic production caller.
- Native transport priority: interruption 5, failure 4, request 3, exceptional success 2, completion 1.

- [ ] **Step 1: Rewrite protocol tests first on both sides**

Use this TypeScript fixture:

```ts
const snapshot = {
  protocolVersion: 3,
  revision: "18446744073709551615",
  contextEpoch: "7",
  mode: "ready",
  isStreaming: false,
  hasActiveTool: false,
  reducedMotion: false,
  renderPolicy: "active",
  avatar: "female",
  scale: "medium",
  dancing: true,
} as const;

const events = [
  "turnCompleted", "turnFailed", "turnInterrupted",
  "requestArrived", "exceptionalSuccess",
].map((kind, sequence) => ({
  protocolVersion: 3,
  sequence: String(sequence),
  contextEpoch: "7",
  kind,
}));
```

Assert rejection of protocol v2, missing/overflow/noncanonical `contextEpoch`, `importance`, `completion`, `dance`, `panelSide`, and any other extra key.

In Swift, construct `CharacterSnapshot(revision: UInt64.max, contextEpoch: 7, ...)` and five `CharacterEvent(sequence:contextEpoch:kind:)` values; compare exact `NSDictionary` wire shapes with protocol version 3 and no removed fields.

- [ ] **Step 2: Run protocol tests and verify v2 failures**

Run:

```bash
cd Character
npm test -- src/protocol.test.ts
cd ..
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO -only-testing:DesktopPetTests/CharacterProtocolTests
```

Expected: both focused suites FAIL on the v2 schemas.

- [ ] **Step 3: Implement exact protocol-v3 models**

Use these TypeScript types:

```ts
export interface CharacterSnapshot {
  protocolVersion: 3;
  revision: bigint;
  contextEpoch: bigint;
  mode: CharacterMode;
  isStreaming: boolean;
  hasActiveTool: boolean;
  reducedMotion: boolean;
  renderPolicy: RenderPolicy;
  avatar: CharacterAvatar;
  scale: CharacterScale;
  dancing: boolean;
}

export type CharacterEventKind =
  | "turnCompleted" | "turnFailed" | "turnInterrupted"
  | "requestArrived" | "exceptionalSuccess";

export interface CharacterEvent {
  protocolVersion: 3;
  sequence: bigint;
  contextEpoch: bigint;
  kind: CharacterEventKind;
}
```

Parse `revision`, `contextEpoch`, and `sequence` with the existing canonical UInt64 helper. Update the ready envelope in `production.ts` to version 3. In Swift, remove `CharacterPanelSide`, `CharacterEventImportance`, `CharacterTurnCompletion`, and `CharacterDance`; add `contextEpoch` to snapshot/event coding and property-list output.

Update current TypeScript behavior tests/helpers to compile against the new kinds. Remove `panelSide` from `PersistentBehavior`; while the temporary `panel` gaze category still exists, map it to the fixed centered target `{ x: 0.5, y: 0.4 }`. Until Task 6 installs the final pools, keep the temporary body mapping deterministic: completion/request use `nod`, failure/interruption use `head_shake`, and exceptional success uses `arms_dance`. The Task 6 commit removes the interruption gesture and all temporary body mappings.

- [ ] **Step 4: Add failing native context/semantic tests**

Replace duration-celebration tests in `CharacterStateAdapterTests.swift` with:

```swift
func testContextEpochAdvancesForTaskAndTurnAndCompletionIsAlwaysOrdinary() {
    var snapshots: [CharacterSnapshot] = []
    var events: [CharacterEvent] = []
    let adapter = CharacterStateAdapter(
        scheduler: ManualCharacterDebounceScheduler(),
        onSnapshot: { snapshots.append($0) },
        onEvent: { events.append($0) }
    )
    adapter.hydrate(presentation: state(), configuration: .default)
    adapter.update(
        presentation: state(health: .working, turnID: "turn-1", petOwnsTurn: true),
        configuration: .default
    )
    let turnEpoch = snapshots.last!.contextEpoch
    adapter.update(presentation: state(turnStatus: .completed), configuration: .default)
    XCTAssertEqual(events.last?.kind, .turnCompleted)
    XCTAssertEqual(events.last?.contextEpoch, turnEpoch)

    adapter.update(
        presentation: state(taskID: "task-2", health: .working, turnID: "turn-2"),
        configuration: .default
    )
    XCTAssertGreaterThan(snapshots.last!.contextEpoch, turnEpoch)
}
```

Add a direct `exceptionalSuccess()` assertion and a test showing request/terminal dedupe is reset and bounded by a new epoch.

For `CharacterCommandQueueTests`, assert that a revision-only snapshot change retains a same-epoch event, an epoch change discards it, and fixed kind priority keeps failure over request while a newer equal-priority event wins.

- [ ] **Step 5: Implement adapter, queue, preferences, and coordinator cleanup**

In `CharacterStateAdapter`:

```swift
private var contextEpoch: UInt64 = 0

private func advanceContext() {
    contextEpoch &+= 1
    seenTerminalEvents.removeAll(keepingCapacity: true)
    seenRequestIDs.removeAll(keepingCapacity: true)
}

func exceptionalSuccess() {
    emit(.exceptionalSuccess)
}

private func emit(_ kind: CharacterEventKind) {
    onEvent(CharacterEvent(
        sequence: nextEventSequence,
        contextEpoch: contextEpoch,
        kind: kind
    ))
    nextEventSequence &+= 1
}
```

Advance once when the selected task changes or a different nonnil turn becomes active; when both happen in one update, advance only once. Put `contextEpoch` in `SnapshotContent` so the authoritative snapshot is published before events. Map every `.completed` terminal status to `.turnCompleted`, regardless of ownership or duration. Map interruption/failure directly. Remove `TrackedTurn.startedAt`, `petOwned`, celebration clocks/state/persistence, and event importance.

In `CharacterCommandQueue`, store `contextEpoch` instead of `snapshotRevision`, reject enqueue when event and latest snapshot epochs differ, invalidate only on epoch change, and use `event.kind.transportPriority`.

Remove `panelSide` from snapshot configuration/coordinator. Remove celebration properties and coding keys from `CharacterPreferences`; Swift's decoder ignores the old stored extra keys, so existing preferences still load without a schema migration.

- [ ] **Step 6: Run all protocol/native bridge tests**

Run:

```bash
cd Character
npm test -- src/protocol.test.ts src/characterRuntime.test.ts src/behaviorDirector.test.ts src/characterBehaviorIntegration.test.ts
npm run typecheck
cd ..
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO -only-testing:DesktopPetTests/CharacterProtocolTests -only-testing:DesktopPetTests/CharacterStateAdapterTests -only-testing:DesktopPetTests/CharacterCommandQueueTests -only-testing:DesktopPetTests/CharacterPreferencesTests -only-testing:DesktopPetTests/CharacterInteractionTests -only-testing:DesktopPetTests/CharacterWebViewHostTests -only-testing:DesktopPetTests/CharacterRuntimeHostedTests
```

Expected: TypeScript tests PASS and typecheck PASS; Xcode reports `** TEST SUCCEEDED **`. A same-epoch event survives ordinary snapshot revisions, while cross-epoch events cannot reach the renderer.

- [ ] **Step 7: Commit protocol-v3 semantic transport**

```bash
git add Character/src/protocol.ts Character/src/protocol.test.ts Character/src/characterRuntime.ts Character/src/characterRuntime.test.ts Character/src/behaviorDirector.ts Character/src/behaviorDirector.test.ts Character/src/characterBehaviorIntegration.test.ts Character/src/production.ts DesktopPet/Character/CharacterProtocol.swift DesktopPet/Character/CharacterStateAdapter.swift DesktopPet/Character/CharacterCommandQueue.swift DesktopPet/Character/CharacterCoordinator.swift DesktopPet/Character/CharacterPreferences.swift DesktopPetTests/CharacterProtocolTests.swift DesktopPetTests/CharacterStateAdapterTests.swift DesktopPetTests/CharacterCommandQueueTests.swift DesktopPetTests/CharacterPreferencesTests.swift DesktopPetTests/CharacterInteractionTests.swift DesktopPetTests/CharacterWebViewHostTests.swift DesktopPetTests/CharacterRuntimeHostedTests.swift
git commit -m "feat: add context-bound character protocol v3"
```

---

### Task 6: Semantic reaction director and simplified gaze/application boundary

**Files:**
- Modify: `Character/src/behaviorDirector.ts`
- Modify: `Character/src/behaviorDirector.test.ts`
- Modify: `Character/src/vrmBehaviorApplicator.ts`
- Modify: `Character/src/vrmBehaviorApplicator.test.ts`
- Modify: `Character/src/productionCharacterRuntime.ts`
- Modify: `Character/src/characterBehaviorIntegration.test.ts`
- Modify: `Character/src/characterRuntime.ts`
- Modify: `Character/src/characterRuntime.test.ts`
- Modify: `Character/src/production.ts`
- Modify: `DesktopPet/Character/CharacterProtocol.swift`
- Modify: `DesktopPet/Character/CharacterWebViewHost.swift`
- Modify: corresponding renderer-message assertions in `DesktopPetTests/CharacterProtocolTests.swift` and `DesktopPetTests/CharacterWebViewHostTests.swift`

**Interfaces:**
- Produces: `BehaviorClock { nowMilliseconds(): number }` and `BehaviorDirectorOptions { clock, random }`.
- `BehaviorSink.playReaction(reaction, lifecycle): boolean` forwards actual lifecycle; `cancelReaction()` has no fake generation argument.
- `PersistentBehavior` contains only expression, expression weight, gaze, and speaking; no body-motion, placeholder, or panel-side field.
- Director history: `Map<MotionPoolId, OneShotMotionId>` updated inside `started()`.
- Renderer-to-native `reactionCompleted` callback is removed because no native consumer exists.

- [ ] **Step 1: Replace old mapping tests with failing semantic-pool tests**

Add a deterministic harness with `random: () => 0` and lifecycle control. Assert:

```ts
it.each([
  ["requestArrived", "hand_raising"],
  ["turnCompleted", "acknowledging"],
  ["turnFailed", "head_shake"],
  ["exceptionalSuccess", "fist_pump"],
] as const)("maps %s through its weighted pool", (kind, motion) => {
  const harness = createHarness({ random: () => 0 });
  harness.director.setSnapshot(makeSnapshot(1n, { contextEpoch: 4n }));
  expect(harness.director.dispatchEvent(makeEvent(1n, 4n, kind))).toBe(true);
  expect(harness.reactions[0]?.reaction.motion).toBe(motion);
});

it("treats interruption as quiet cancellation", () => {
  const harness = createHarness();
  harness.director.setSnapshot(makeSnapshot(1n, { contextEpoch: 4n }));
  harness.director.dispatchEvent(makeEvent(1n, 4n, "turnCompleted"));
  harness.director.dispatchEvent(makeEvent(2n, 4n, "turnInterrupted"));
  expect(harness.cancelReaction).toHaveBeenCalledOnce();
  expect(harness.reactions).toHaveLength(1);
});
```

Also test semantic priority, equal-priority newest replacement, stale/future epoch acceptance-with-drop, context cancellation, Reduced Motion cancellation/suppression, Dancing preemption/resumption, and selection history remaining unchanged until `started()`.

- [ ] **Step 2: Run behavior/applicator tests and verify old mapping failure**

Run:

```bash
cd Character
npm test -- src/behaviorDirector.test.ts src/vrmBehaviorApplicator.test.ts src/characterBehaviorIntegration.test.ts
```

Expected: FAIL because the current director still uses fixed nod/head-shake/dance mappings and the sink has completion-only callbacks.

- [ ] **Step 3: Narrow persistent behavior and center request gaze**

Use:

```ts
export type BehaviorGaze = "ambient" | "user" | "focused" | "searching";

export interface PersistentBehavior {
  expression: BehaviorExpression;
  expressionWeight: number;
  gaze: BehaviorGaze;
  speaking: boolean;
}
```

Map `needsFolder`, `needsApproval`, `needsAttention`, and `needsInput` to centered `user` gaze. Keep working as `focused`, connecting as `searching`, and ready/offline/error/unknown as their current expression with ambient gaze where applicable. Streaming changes only `speaking`.

`VrmBehaviorApplicator.applyPersistent()` stores face/gaze state and does not request a body motion. `AnimationController` already starts and returns to `standing_idle`. Delete `persistentMotionFor()` use from the applicator and delete the panel gaze branch.

- [ ] **Step 4: Implement semantic scheduling with one active and one pending event**

Represent active work explicitly:

```ts
type ReactionClass = "ambient" | "semantic" | "dance";

interface ActiveReaction {
  generation: number;
  class: ReactionClass;
  pool: MotionPoolId | null;
  event: CharacterEvent | null;
  motion: OneShotMotionId;
}

interface PendingSemantic {
  event: CharacterEvent;
  priority: number;
}
```

For semantic dispatch:

1. Reject malformed/duplicate sequence in `ProductionCharacterRuntime` as today.
2. Return `true` but do nothing for mismatched epoch, Reduced Motion, or suspended policy.
3. Interruption clears pending, cancels active body work, and reconciles Dancing/idle without selecting.
4. A semantic event cancels an active ambient gesture or dance and starts immediately.
5. While a semantic gesture is active, retain only the higher-priority pending semantic event; newest wins ties.
6. Select only when starting, then pass `started`, `completed`, and `cancelled` callbacks to the sink.
7. In `started`, record `lastStartedByPool.set(pool, motion)`.
8. In `completed`, release the slot, start a still-valid pending event, or reconcile Dancing.
9. In `cancelled`, release only when the callback generation still matches.

Use `selector(MOTION_POOLS[pool], lastStartedByPool.get(pool) ?? null, random)` exactly once per start attempt. If `sink.playReaction()` returns false, release the slot without changing history or drawing again.

- [ ] **Step 5: Wire true cancellation and remove the unused native completion callback**

Change `BehaviorMotionPort` to:

```ts
export interface BehaviorMotionPort {
  playReaction(id: OneShotMotionId, lifecycle: OneShotLifecycle): boolean;
  cancelReaction(): void;
}
```

Production wiring is:

```ts
const motionPort: BehaviorMotionPort = {
  playReaction: (id, lifecycle) => controller.requestMotion(id, lifecycle),
  cancelReaction: () => controller.cancelOneShot(),
};
```

Delete `reactionCompleted` from `NativeCallback`, the browser native envelope, Swift `CharacterRendererMessage`, trusted-message branching, and their tests. No replacement callback is added.

- [ ] **Step 6: Run semantic behavior, runtime, and bridge tests**

Run:

```bash
cd Character
npm test -- src/behaviorDirector.test.ts src/vrmBehaviorApplicator.test.ts src/characterBehaviorIntegration.test.ts src/characterRuntime.test.ts
npm run typecheck
cd ..
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO -only-testing:DesktopPetTests/CharacterProtocolTests -only-testing:DesktopPetTests/CharacterWebViewHostTests
```

Expected: all focused tests PASS; no semantic reaction is selected for interruption, stale epochs, Reduced Motion, or suspension; production cancellation reaches `AnimationController.cancelOneShot()`.

- [ ] **Step 7: Commit semantic scheduling**

```bash
git add Character/src/behaviorDirector.ts Character/src/behaviorDirector.test.ts Character/src/vrmBehaviorApplicator.ts Character/src/vrmBehaviorApplicator.test.ts Character/src/productionCharacterRuntime.ts Character/src/characterBehaviorIntegration.test.ts Character/src/characterRuntime.ts Character/src/characterRuntime.test.ts Character/src/production.ts DesktopPet/Character/CharacterProtocol.swift DesktopPet/Character/CharacterWebViewHost.swift DesktopPetTests/CharacterProtocolTests.swift DesktopPetTests/CharacterWebViewHostTests.swift
git commit -m "feat: schedule context-safe semantic reactions"
```

---

### Task 7: Pointer greeting, quiet restlessness, and long-work clocks

**Files:**
- Modify: `Character/src/behaviorDirector.ts`
- Modify: `Character/src/behaviorDirector.test.ts`
- Modify: `Character/src/characterRuntime.test.ts`

**Interfaces:**
- Consumes: injected `BehaviorClock` and `random` from Task 6.
- Adds no timer objects; all eligibility is evaluated from injected monotonic milliseconds during `setPointer()`, `setSnapshot()`, and `tick()`.
- Ambient start uses the same sink lifecycle and selector path as semantic start, with `event: null` and no pending slot.

- [ ] **Step 1: Add failing pointer-entry tests**

Use a mutable fake clock and lifecycle-controlled sink:

```ts
it("greets on eligible null-to-present entry and enforces a start-based cooldown", () => {
  const harness = createHarness({ now: 0, random: () => 0 });
  harness.director.setSnapshot(makeSnapshot(1n, { mode: "ready" }));
  harness.director.setPointer({ x: 0.5, y: 0.5 });
  expect(harness.reactions.at(-1)?.reaction.motion).toBe("standing_greeting");
  harness.start(0);
  harness.complete(0);
  harness.director.setPointer(null);
  harness.clock.now = 119_999;
  harness.director.setPointer({ x: 0.6, y: 0.5 });
  expect(harness.reactions).toHaveLength(1);
  harness.director.setPointer(null);
  harness.clock.now = 120_000;
  harness.director.setPointer({ x: 0.6, y: 0.5 });
  expect(harness.reactions).toHaveLength(2);
});
```

Extend the Task 6 harness with these concrete controls used by the timing tests:

```ts
const clock = { now: options.now ?? 0, nowMilliseconds: () => clock.now };
const EMPTY_AMBIENT_FRAME = {
  blinkWeight: 0,
  unattendedGaze: null,
  vowelWeight: 0,
};
const start = (index: number) => reactions[index]?.lifecycle.started();
const complete = (index: number) => reactions[index]?.lifecycle.completed();
const tickAt = (milliseconds: number) => {
  clock.now = milliseconds;
  director.tick(0, EMPTY_AMBIENT_FRAME);
};
```

Also assert no greeting for pointer movement without an intervening `null`, working mode, active reaction, Reduced Motion, Dancing, or suspended policy; ambient greetings never become pending.

- [ ] **Step 2: Add failing restlessness and long-work tests**

```ts
it("requires one continuous four-to-six minute quiet interval", () => {
  const harness = createHarness({ now: 0, random: () => 0 });
  harness.director.setSnapshot(makeSnapshot(1n, { mode: "ready" }));
  harness.tickAt(239_999);
  expect(harness.reactions).toEqual([]);
  harness.tickAt(240_000);
  expect(harness.reactions.at(-1)?.reaction.motion).toBe("weight_shift");
});

it("thinks once after twenty-five continuous silent work seconds per epoch", () => {
  const harness = createHarness({ now: 0, random: () => 0 });
  harness.director.setSnapshot(makeSnapshot(1n, {
    contextEpoch: 8n, mode: "working", isStreaming: false,
  }));
  harness.tickAt(24_999);
  expect(harness.reactions).toEqual([]);
  harness.tickAt(25_000);
  expect(harness.reactions.at(-1)?.reaction.motion).toBe("thinking");
  harness.complete(0);
  harness.tickAt(60_000);
  expect(harness.reactions).toHaveLength(1);
});
```

Test that pointer presence, any active/pending reaction, non-ready mode, Dancing, Reduced Motion, or suspension discards the restlessness deadline. Test that streaming/leaving work resets accumulated long-work time; crossing the threshold while busy consumes and drops that epoch's one opportunity.

- [ ] **Step 3: Run timing tests and verify no ambient body behavior exists**

Run:

```bash
cd Character
npm test -- src/behaviorDirector.test.ts
```

Expected: FAIL because pointer entry only affects gaze and no body eligibility clocks exist.

- [ ] **Step 4: Implement pointer entry and cooldown**

Add fields:

```ts
private pointerTarget: NormalizedPointer | null = null;
private pointerGreetingAvailableAt = 0;
```

In `setPointer`, store the previous target, update the gaze target, and on `previous === null && pointer !== null` call `tryStartAmbient("pointerEntry")`. On lifecycle `started`, set `pointerGreetingAvailableAt = clock.nowMilliseconds() + 120_000`. Do not start cooldown on selection or rejected playback.

- [ ] **Step 5: Implement continuously eligible quiet and work clocks**

Add:

```ts
private restlessnessDeadline: number | null = null;
private longWorkStartedAt: number | null = null;
private longWorkConsumedEpoch: bigint | null = null;
```

At each tick:

```ts
if (isRestlessnessEligible()) {
  this.restlessnessDeadline ??=
    now + 240_000 + 120_000 * this.random();
  if (now >= this.restlessnessDeadline) {
    this.restlessnessDeadline = null;
    this.tryStartAmbient("restlessness");
  }
} else {
  this.restlessnessDeadline = null;
}

if (isSilentWorking() && this.longWorkConsumedEpoch !== snapshot.contextEpoch) {
  this.longWorkStartedAt ??= now;
  if (now - this.longWorkStartedAt >= 25_000) {
    this.longWorkConsumedEpoch = snapshot.contextEpoch;
    this.longWorkStartedAt = null;
    this.tryStartAmbient("longWork");
  }
} else if (!isSilentWorking()) {
  this.longWorkStartedAt = null;
}
```

On epoch change, clear deadline/start/consumed state. On suspension, clear restlessness, long-work start, and pending semantic state but retain the active reaction so playback freezes. On resume, clocks begin from zero. The `idle` render policy remains eligible.

- [ ] **Step 6: Run director and runtime timing tests**

Run:

```bash
cd Character
npm test -- src/behaviorDirector.test.ts src/characterRuntime.test.ts
npm run typecheck
```

Expected: PASS with exact 120-second, 4–6-minute, and 25-second boundaries; ambient opportunities never queue or retry.

- [ ] **Step 7: Commit ambient body behavior**

```bash
git add Character/src/behaviorDirector.ts Character/src/behaviorDirector.test.ts Character/src/characterRuntime.test.ts
git commit -m "feat: add bounded ambient character gestures"
```

---

### Task 8: End-to-end runtime behavior and embedded renderer

**Files:**
- Modify: `Character/src/characterBehaviorIntegration.test.ts`
- Modify: `Character/src/productionCharacterRuntime.ts`
- Modify: `Character/src/production.ts`
- Modify: `Character/src/main.ts`
- Modify: `Character/Embedded/production.html`
- Modify: `Character/Embedded/assets/character.js`
- Modify: `Character/Embedded/assets/production.css`

**Interfaces:**
- Production director construction injects `{ nowMilliseconds: () => performance.now() }` and `Math.random` once.
- Developer audition page can directly play every production one-shot and always returns to Standard Idle.
- Embedded ready handshake is protocol v3 and contains no development controls or public assets.

- [ ] **Step 1: Add one failing end-to-end lifecycle test**

Build the existing real `AnimationController` + `VrmBehaviorApplicator` + `BehaviorDirector` harness around a deterministic RNG. Capture the real mixer and clips explicitly:

```ts
const mixer = new AnimationMixer(vrm.scene);
const clips = new Map<MotionId, AnimationClip>();
const adapters: PlaybackAdapters = {
  prepareVrm: vi.fn(),
  createMixer: () => mixer,
  createClip: (id) => {
    const clip = syntheticClip(id, id === "acknowledging" ? 0.5 : 10);
    clips.set(id, clip);
    return clip;
  },
  disposeVrm: vi.fn(),
};
```

Assert this sequence:

```ts
director.setSnapshot(snapshot(1n, { contextEpoch: 2n, mode: "ready" }));
director.dispatchEvent(event(1n, 2n, "turnCompleted"));
controller.update(0.25);
const acknowledging = mixer.existingAction(clips.get("acknowledging")!)!;
mixer.dispatchEvent({ type: "finished", action: acknowledging, direction: 1 });
controller.update(0);
controller.update(0.25);

expect(transitionStarts).toEqual(["acknowledging", "standing_idle"]);
expect(controller.snapshot.motion).toBe("standing_idle");
expect(director.hasActiveReaction).toBe(false);
```

Add a second sequence where an ambient `weight_shift` is preempted by `turnFailed`; assert the ambient lifecycle is cancelled, `head_shake` starts once, and no stale ambient completion mutates the director.

- [ ] **Step 2: Run the integration test and verify any remaining wiring failure**

Run:

```bash
cd Character
npm test -- src/characterBehaviorIntegration.test.ts
```

Expected: FAIL if any production port still drops cancellation/start callbacks or returns to an obsolete motion.

- [ ] **Step 3: Finish production and developer wiring**

Construct the director with:

```ts
const director = new BehaviorDirector(applicator, {
  clock: { nowMilliseconds: () => performance.now() },
  random: Math.random,
});
```

In `main.ts`, use one no-op lifecycle constant for manual one-shot audition:

```ts
const AUDITION_LIFECYCLE = {
  started: () => undefined,
  completed: () => undefined,
  cancelled: () => undefined,
};

button.addEventListener("click", () => {
  if (motion.role === "persistent") controller.requestMotion(motion.id);
  else controller.requestMotion(motion.id, AUDITION_LIFECYCLE);
});
```

Do not add production debug controls, event injection, gaze choreography, or per-motion transition values.

- [ ] **Step 4: Regenerate and verify the embedded renderer**

Run:

```bash
cd Character
npm run sync:embedded
npm run verify:embedded
npm test -- src/characterBehaviorIntegration.test.ts
npm run typecheck
```

Expected: PASS; `Embedded` contains only `production.html`, `assets/character.js`, and `assets/production.css`; ready handshake is v3.

- [ ] **Step 5: Commit integrated runtime and generated embedded files**

```bash
git add Character/src/characterBehaviorIntegration.test.ts Character/src/productionCharacterRuntime.ts Character/src/production.ts Character/src/main.ts Character/Embedded/production.html Character/Embedded/assets/character.js Character/Embedded/assets/production.css
git commit -m "feat: integrate alive character runtime"
```

---

### Task 9: Documentation, complete verification, and two-avatar motion acceptance

**Files:**
- Modify: `README.md`
- Modify: `Character/README.md`
- Modify only if a motion fails visual acceptance: `Character/asset-manifest.json`, `Character/src/behaviorPolicy.ts`, generated catalog/resource lists, and their exact tests.

**Interfaces:**
- Documents the public development/build workflow and final behavior policy.
- Produces a release candidate with every production one-shot accepted on both avatars or removed from its pool and production manifest.

- [ ] **Step 1: Update documentation with exact final behavior**

In `README.md`, replace celebration-timing persistence and temporary standing-idle language with:

```markdown
Character preferences persist avatar, size, normalized display placement, and
interaction/motion settings. Behavioral selection history and timing are
runtime-only and no task content is persisted.

The character normally loops Standard Idle. Pointer entry, prolonged ready
quiet, prolonged silent work, requests, completion, failure, and explicit
exceptional success may trigger bounded weighted one-shots. Reduced Motion
suppresses these reactions. Manual Dancing remains an explicit separate mode.
```

In `Character/README.md`, document `npm run sync:assets`, `npm run check:assets`, generated files as read-only outputs, manifest-approved production copying, quarantine behavior, and the two-avatar audition command `npm run dev`.

- [ ] **Step 2: Run the complete automated renderer gate**

Run:

```bash
cd Character
npm run check
```

Expected: all Vitest tests PASS; typecheck PASS; development build PASS; production build/verifier reports 36 files, 2 avatars, and 31 motions; embedded freshness PASS.

- [ ] **Step 3: Run the complete macOS test gate**

Run:

```bash
cd ..
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO
```

Expected: `** TEST SUCCEEDED **` with no protocol-v2, panel-side, celebration-duration, or obsolete callback expectations.

- [ ] **Step 4: Audit repository and bundle inventory**

Run:

```bash
git diff --check
rg -n "protocolVersion: 2|protocolVersion\": 2|panelSide|explicitCelebration|celebrationArms|celebrationSnake|lastCelebrationTime|nextDance|motions/talking.vrma|Idle Transition.vrma" Character/src Character/scripts Character/Embedded DesktopPet DesktopPetTests README.md Character/README.md
```

Expected: no obsolete behavioral/protocol references. `Idle Transition.vrma` appears only in the quarantined manifest record, the generated quarantined catalog, and tests asserting exclusion.

- [ ] **Step 5: Audition every production one-shot on both avatars**

Run:

```bash
cd Character
npm run dev
```

In the developer page, select Female then Male. For every one-shot button, start from Standard Idle and inspect entry, full playback, and return. Reject a motion for any obvious foot sliding, persistent root displacement, hand/body intersection, camera clipping, broken retargeting, or unacceptable idle seam. Also verify Standard Idle itself loops without a visible hitch.

If a motion fails, remove it from its behavior pool and mark it `quarantined` in `asset-manifest.json`; then run `npm run sync:assets`, update the exact pool/catalog tests, and repeat Steps 2–5. Do not add a private crossfade, root correction, or pose fix.

- [ ] **Step 6: Exercise behavior timing in the packaged app**

Smoke-test these observable cases:

1. Ready + pointer entry produces one greeting; movement inside does not retrigger; re-entry before 120 seconds stays quiet.
2. Continuous Ready quiet produces no restlessness before four minutes and one bounded gesture by six minutes.
3. Silent Working produces one Thinking-pool gesture at 25 seconds; streaming resets the continuous clock; the same epoch cannot think twice.
4. A new request raises the hand once.
5. Ordinary completion acknowledges; failure uses the failure pool; interruption returns quietly.
6. A test/developer call to `exceptionalSuccess()` uses the exceptional pool; ordinary completion never does.
7. A semantic event preempts ambient work; semantic work holds at most one pending event.
8. Reduced Motion suppresses all sampled one-shots.
9. Pause freezes an in-progress gesture, drops new reactions, and restarts eligibility clocks on resume.
10. Manual Dancing alternates its existing dances, blocks ambient gestures, yields to semantic reactions, and resumes.
11. Task switch, new turn epoch, avatar replacement, and renderer disposal cannot deliver a stale completion.

- [ ] **Step 7: Commit docs and any acceptance-driven removals**

```bash
git add README.md Character/README.md Character/asset-manifest.json Character/src/behaviorPolicy.ts Character/src/catalog.generated.ts Character/generated/catalog-assets.sh Character/XcodeCharacterInputs.xcfilelist Character/XcodeCharacterOutputs.xcfilelist Character/src/weightedMotionSelector.test.ts Character/src/catalog.test.ts Character/src/productionCatalog.test.ts
git commit -m "docs: finalize alive character behavior workflow"
```

- [ ] **Step 8: Record final clean verification state**

Run:

```bash
git status --short
git log -12 --oneline
```

Expected: clean worktree and one focused commit for each completed task plus the approved design/plan documentation commits. If visual acceptance removed assets, the final asset count reported by the checks matches the reduced manifest exactly rather than the original 31.
