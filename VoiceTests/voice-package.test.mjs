import assert from "node:assert/strict";
import { lstatSync, readFileSync, readdirSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import test from "node:test";

const root = path.resolve(
  path.dirname(fileURLToPath(import.meta.url)),
  "..",
);
const voice = path.join(root, "VoiceResources", "Voice");
const htmlPath = path.join(voice, "voice.html");
const runtimePath = path.join(voice, "voice-runtime.mjs");

test("voice bundle has exactly two canonical regular files", () => {
  const names = readdirSync(voice).sort();
  assert.deepEqual(names, ["voice-runtime.mjs", "voice.html"]);
  for (const name of names) {
    const value = lstatSync(path.join(voice, name));
    assert.equal(value.isFile(), true);
    assert.equal(value.isSymbolicLink(), false);
  }
});

test("voice document uses one classic external local script and no network", () => {
  const html = readFileSync(htmlPath, "utf8");
  assert.equal((html.match(/<script\b/g) ?? []).length, 1);
  assert.match(
    html,
    /<script src="voice-runtime\.mjs"><\/script>/,
  );
  assert.doesNotMatch(html, /<script[^>]*type="module"/);
  assert.match(html, /default-src 'none'/);
  assert.match(html, /script-src 'self'/);
  assert.match(html, /connect-src 'none'/);
  assert.doesNotMatch(html, /https?:|data:/);
});

test("runtime publishes its global factory and browser bootstrap", () => {
  const runtime = readFileSync(runtimePath, "utf8");
  assert.doesNotMatch(runtime, /^export\b/m);
  assert.match(
    runtime,
    /globalThis\.createVoiceRuntime = createVoiceRuntime;/,
  );
  assert.match(runtime, /globalThis\.desktopPetVoice/);
});
