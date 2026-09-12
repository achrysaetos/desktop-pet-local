# Character renderer proof of concept

This directory is a standalone Vite + TypeScript harness for the repository's
existing VRM 1.0 avatars and VRMA 1.0 motions. It is intentionally separate
from the macOS target.

## Run

Use Node.js 20.19 or newer (Node.js 22.12 or newer is also supported).

```sh
npm ci
npm run dev
```

Vite prints the local URL, normally `http://localhost:5173/`. The page starts
with the female avatar playing Standard Idle. The remaining production motion
buttons are one-shots and return to Standard Idle when finished. Use this page
to audition shared production motions on both avatars, female dances only on
Female, and male dances only on Male before accepting an asset for packaging.
All motion buttons remain visible while motions incompatible with the selected
avatar are disabled.

## Verify

```sh
npm test
npm run build
# Run the complete renderer gate, including production and embedded artifacts:
npm run check
```

The asset manifest is the source of truth for production and quarantined
avatars and motions. After editing `asset-manifest.json`, regenerate its tracked
outputs and then verify them:

```sh
npm run sync:assets
npm run check:assets
```

`sync:assets` validates the manifest and source files, then regenerates
`src/catalog.generated.ts`, `generated/catalog-assets.sh`,
`XcodeCharacterInputs.xcfilelist`, and `XcodeCharacterOutputs.xcfilelist`.
These files are read-only generated outputs: do not edit them by hand. The
asset check also validates the structure of every production motion.

The production-only gate is also available separately:

```sh
npm run check:production
```

After changing renderer TypeScript, HTML, CSS, or build configuration, regenerate
the tracked browser artifacts and review their diff:

```sh
npm run sync:embedded
npm run check:embedded
```

`sync:embedded` uses the repository's pinned TypeScript and Vite dependencies.
If `node_modules` is absent, bootstrap it explicitly with
`cd Character && npm ci`. `check:embedded` performs a clean temporary build and
requires it to be byte-identical to the three tracked files under `Embedded/`.
The complete `npm run check` command includes this freshness check.

Normal macOS Xcode builds do not require Node.js or `node_modules`. The sandboxed
resource phase performs filesystem-only staging of the three reviewed
`Embedded/` files plus only the models and motions approved for production by
the manifest. Its generated exact input and output file lists prevent
quarantined assets, dependency directories, development files, or other
incidental content from entering the application bundle. Xcode never runs
`npm`, `npx`, TypeScript, Vite, or a network operation.

Two-avatar motion audition (`npm run dev`):

1. On Female, inspect Standard Idle for a clean loop seam. Starting from
   Standard Idle each time, play every shared one-shot and female dance through
   its entry, full body, and return seam.
2. Repeat the shared one-shots and male dances on Male. Reject obvious foot
   sliding, persistent root displacement, hand/body intersections, camera
   clipping, broken retargeting, or an unacceptable idle seam on either avatar.
3. Select the other avatar and confirm replacement completes without a page
   reload. Rapidly alternate avatar selections and motion buttons; transitions
   must not snap, an old avatar must never arrive late, and only the latest
   queued motion may start after a crossfade.
4. In the browser network panel, filter for `.vrma`. Confirm each production
   motion is fetched once during the page lifetime, including after avatar
   switches.

A motion rejected during this audition must be removed from every behavior
pool and marked `"availability": "quarantined"` in `asset-manifest.json`.
Run `npm run sync:assets`, update exact pool/catalog inventory tests, and repeat
the complete gate and both-avatar audition. Quarantined records stay in the
manifest and generated quarantined catalog for traceability, but are excluded
from the runtime catalog, manifest-approved production copy list, Xcode
resource lists, and application bundle. Do not compensate for a rejected asset
with asset-specific pose fixes, private transitions, or root correction.

The files under `public/models/`, `public/motions-v2/`, and `public/dances/`
are immutable inputs. The development build can serve all manifest sources for
audition, while production and Xcode packaging copy only manifest-approved
production assets without modifying them.

## Production motion policy

The desktop integration keeps motion selection declarative. Standard Idle is
the normal persistent loop. Pointer entry, prolonged ready quiet, prolonged
silent work, requests, completion, failure, and explicit exceptional success
may select bounded weighted one-shots from the behavior policy. Reduced Motion
suppresses those reactions. Manual Dancing remains a separate explicit mode:
it selects compatible dances with equal weight and avoids the most recently
started dance when another compatible dance exists. Replacing or quarantining
a motion requires manifest and policy changes rather than renderer branches.

The Hand Raising asset is quarantined because its raised hand clips outside the
camera frame. Its request pool is intentionally empty: request events are
consumed without a selector draw, fallback motion, or preemption of active
ambient, dance, or semantic body work. An accepted replacement must pass the
same two-avatar audition before restoring that reaction.

Victory is also quarantined for camera clipping. Exceptional success therefore
samples only Fist Pump or Clapping.

Production resources are generated from the tracked sources and committed under
`Embedded/` for deterministic native packaging. Generated `dist/`,
`node_modules`, TypeScript sources, tests, source maps, development controls,
and remote references in executable HTML, JavaScript, or CSS are not shipped in
the macOS application bundle. The byte-identical VRM files retain inert
license/source URLs in binary metadata; the production CSP and WebKit file-read
scope prevent those strings from becoming network access.

To replace a motion, update the declarative manifest path, role, availability,
its catalog tests, and the expected production asset inventory, then run
`npm run sync:assets`. Do not add asset-specific branches to the behavior
director. Every production motion must pass the two-avatar audition; a
persistent motion must also pass a manual loop-seam review before its catalog
entry is accepted for production.

Renderer failure is intentionally nonfatal to the desktop app. The native
shared menu exposes **Retry Character** in its **Character** submenu after
fallback while the Codex session, attention panel, and pending requests continue
operating. For a build-time failure, run `npm run check` first. If an embedded
freshness check fails, run
`npm run sync:embedded`, inspect the generated diff, and run the check again. A
missing dependency affects renderer development only; use the explicit
bootstrap command above. It does not prevent a normal Xcode build from staging
the already-reviewed embedded renderer.
