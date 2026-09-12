import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";

import { VRMAnimationLoaderPlugin } from "@pixiv/three-vrm-animation";
import { GLTFLoader } from "three/addons/loaders/GLTFLoader.js";

import { loadManifest } from "./sync-asset-manifest.mjs";

const publicDirectory = new URL("../public/", import.meta.url);

export async function validateProductionMotionAssets() {
  const manifest = loadManifest();
  const paths = manifest.motions
    .filter(({ availability }) => availability === "production")
    .map(({ path }) => path);
  const loader = new GLTFLoader();
  loader.register((parser) => new VRMAnimationLoaderPlugin(parser));

  for (const path of paths) {
    const bytes = await readFile(new URL(path, publicDirectory));
    const arrayBuffer = bytes.buffer.slice(
      bytes.byteOffset,
      bytes.byteOffset + bytes.byteLength,
    );
    const gltf = await loader.parseAsync(arrayBuffer, "");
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
  }

  return paths.length;
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  try {
    const count = await validateProductionMotionAssets();
    console.log(`Validated ${count} production motion assets.`);
  } catch (error) {
    console.error(error instanceof Error ? error.message : String(error));
    process.exitCode = 1;
  }
}
