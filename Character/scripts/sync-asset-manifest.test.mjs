import { mkdir, mkdtemp, rm, symlink, writeFile } from "node:fs/promises";
import { spawnSync } from "node:child_process";
import { dirname, join } from "node:path";
import { tmpdir } from "node:os";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";
import manifest from "../asset-manifest.json" with { type: "json" };
import {
  loadManifest,
  productionAssetPaths,
  renderArtifacts,
  renderCatalog,
  validateManifest,
} from "./sync-asset-manifest.mjs";

const characterDirectory = fileURLToPath(new URL("..", import.meta.url));
const syncScript = join(characterDirectory, "scripts", "sync-asset-manifest.mjs");

const productionIds = [
  "standing_idle", "standing_greeting", "quick_formal_bow", "thankful",
  "weight_shift", "neck_stretching", "looking_down", "look_around",
  "shoulder_rubbing", "happy", "looking_behind", "listening_to_music",
  "texting", "bashful", "thinking", "excited",
  "acknowledging", "nod", "head_nod_yes", "lengthy_head_nod",
  "relieved_sigh", "head_shake", "shaking_head_no", "reacting", "pouting",
  "fist_pump", "clapping",
  "female_dance_i", "female_dance_ii", "female_dance_iii",
  "female_dance_iv", "female_dance_v", "male_dance_i", "male_dance_ii",
];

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

describe("asset manifest", () => {
  it("contains one persistent idle, thirty four production motions, and three quarantines", () => {
    expect(validateManifest(manifest)).toEqual([]);
    expect(manifest.motions.filter(({ availability }) => availability === "production")
      .map(({ id }) => id)).toEqual(productionIds);
    expect(manifest.motions.filter(({ availability }) => availability === "quarantined")
      .map(({ id }) => id)).toEqual([
        "hand_raising",
        "victory",
        "idle_transition",
      ]);
    expect(manifest.motions.filter(({ role, availability }) =>
      role === "persistent" && availability === "production"
    ).map(({ id }) => id)).toEqual(["standing_idle"]);
  });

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

    const wrongKind = validSpecializedManifest();
    wrongKind.motions[1].kind = "gesture";

    const emptyAvatars = validSpecializedManifest();
    emptyAvatars.motions[1].avatars = [];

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
    expect(validateManifest(wrongKind)).toContain(
      'motions[1].kind must be "dance"',
    );
    expect(validateManifest(emptyAvatars)).toContain(
      "motions[1].avatars must be a non-empty array",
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

  it("rejects the retired top-level motion root", () => {
    const retiredRoot = validSpecializedManifest();
    retiredRoot.motions[0].path = "motions/legacy.vrma";

    expect(validateManifest(retiredRoot)).toContain(
      "motions[0].path must use motions-v2/ or dances/",
    );
  });

  it("renders a stable const catalog", () => {
    expect(renderCatalog(manifest)).toContain("export const GENERATED_MOTIONS");
    expect(renderCatalog(manifest)).toContain('id: "standing_idle"');
    expect(renderCatalog(manifest)).toContain('id: "idle_transition"');
    expect(renderCatalog(validSpecializedManifest())).toContain(
      'kind: "dance", avatars: ["female"]',
    );
  });

  it("renders exact production packaging artifacts", () => {
    const artifacts = renderArtifacts(manifest, "fixture-hash");
    expect(artifacts.catalogAssetsShell).toContain("manifest_sha256='fixture-hash'");
    expect(artifacts.xcodeInputs).toContain(
      "$(SRCROOT)/Character/public/motions-v2/Standard Idle.vrma",
    );
    expect(artifacts.xcodeOutputs).not.toContain("Idle Transition.vrma");
    expect(artifacts.xcodeInputs).not.toContain("Hand Raising.vrma");
    expect(artifacts.xcodeOutputs).not.toContain("Hand Raising.vrma");
    expect(artifacts.xcodeInputs).not.toContain("Victory.vrma");
    expect(artifacts.xcodeOutputs).not.toContain("Victory.vrma");
    expect(artifacts.xcodeOutputs).toContain(
      "$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/Character/dances",
    );
    expect(productionAssetPaths(manifest)).toHaveLength(36);
  });

  it("structurally validates every production motion", async () => {
    const { validateProductionMotionAssets } = await import("./validate-motion-assets.mjs");

    await expect(validateProductionMotionAssets()).resolves.toBe(34);
  }, 30_000);

  it("reports invalid manifest records deterministically", () => {
    expect(validateManifest({
      avatars: [{ id: "Female", label: "Female", path: "models/../female.vrm" }],
      motions: [{
        id: "standing_idle",
        label: "Idle",
        path: "motions-v2/Idle.vrma",
        role: "persistent",
        loop: "once",
        availability: "production",
        unexpected: true,
      }],
    })).toEqual([
      'avatars[0].id must match ^[a-z][a-z0-9_]*$',
      'avatars[0].path must not contain . or .. segments',
      'motions[0] has unknown key "unexpected"',
      'motions[0] role "persistent" must use loop "repeat"',
    ]);
  });

  it("reports duplicate IDs and paths", () => {
    const duplicateId = structuredClone(manifest);
    duplicateId.motions[1].id = "standing_idle";
    const duplicatePath = structuredClone(manifest);
    duplicatePath.motions[1].path = "motions-v2/Standard Idle.vrma";

    expect(validateManifest(duplicateId)).toContain(
      'duplicate motion id: "standing_idle" at index 1',
    );
    expect(validateManifest(duplicatePath)).toContain(
      'duplicate motion path: "motions-v2/Standard Idle.vrma" at index 1',
    );
  });

  it("rejects an invalid production persistent set", () => {
    const invalidPersistentSet = structuredClone(manifest);
    invalidPersistentSet.motions[0].id = "alternate_idle";

    expect(validateManifest(invalidPersistentSet)).toContain(
      "production persistent motions must be exactly standing_idle",
    );
  });

  it("rejects nonproduction persistent motions", () => {
    const nonproductionPersistent = structuredClone(manifest);
    nonproductionPersistent.motions[0].availability = "quarantined";

    expect(validateManifest(nonproductionPersistent)).toEqual(expect.arrayContaining([
      "motions[0] persistent motions must be production",
      "production persistent motions must be exactly standing_idle",
    ]));
  });

  it.each(["directory", "symlink"])("loadManifest rejects a %s source", async (kind) => {
    const fixture = await createManifestFixture(kind);

    try {
      expect(() => loadManifest(fixture.options)).toThrow(
        `avatar source must be a regular nonsymlink file: ${fixture.invalidPath}`,
      );
    } finally {
      await rm(fixture.directory, { force: true, recursive: true });
    }
  });

  it.each([
    { arguments: ["unexpected"] },
    { arguments: ["--check", "unexpected"] },
    { arguments: ["--unexpected"] },
  ])("rejects unsupported CLI arguments: $arguments", ({ arguments: arguments_ }) => {
    const result = spawnSync(process.execPath, [syncScript, ...arguments_], {
      cwd: characterDirectory,
      encoding: "utf8",
    });

    expect(result.status).not.toBe(0);
    expect(result.stderr).toContain(
      "Usage: node scripts/sync-asset-manifest.mjs [--check]",
    );
  });
});

async function createManifestFixture(kind) {
  const directory = await mkdtemp(join(tmpdir(), "asset-manifest-"));
  const publicDirectory = join(directory, "public");
  const fixtureManifest = structuredClone(manifest);
  const invalidPath = "models/invalid.vrm";
  fixtureManifest.avatars[0].path = invalidPath;

  for (const record of [...fixtureManifest.avatars, ...fixtureManifest.motions]) {
    const sourcePath = join(publicDirectory, record.path);
    await mkdir(dirname(sourcePath), { recursive: true });
    if (record.path !== invalidPath) {
      await writeFile(sourcePath, "fixture");
    }
  }

  const invalidSourcePath = join(publicDirectory, invalidPath);
  if (kind === "directory") {
    await mkdir(invalidSourcePath);
  } else {
    const targetPath = join(dirname(invalidSourcePath), "target.vrm");
    await writeFile(targetPath, "fixture");
    await symlink("target.vrm", invalidSourcePath);
  }

  const manifestPath = join(directory, "asset-manifest.json");
  await writeFile(manifestPath, JSON.stringify(fixtureManifest));
  return { directory, invalidPath, options: { manifestPath, publicDirectory } };
}
