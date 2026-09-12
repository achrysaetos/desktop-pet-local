import { cp, mkdtemp, mkdir, rm, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it } from "vitest";

import * as verifier from "./verify-embedded-build.mjs";

const temporaryDirectories = [];
const validPolicy = [
  "default-src 'none'",
  "script-src 'self'",
  "style-src 'self'",
  "connect-src 'self' blob: desktop-pet-asset:",
  "img-src 'self' blob: data:",
  "font-src 'none'",
  "media-src 'none'",
  "object-src 'none'",
  "frame-src 'none'",
  "worker-src 'none'",
  "base-uri 'none'",
  "form-action 'none'",
].join("; ");
const executableTags = [
  '<link rel="stylesheet" href="./assets/production.css">',
  '<script defer src="./assets/character.js"></script>',
].join("");

afterEach(async () => {
  await Promise.all(
    temporaryDirectories.splice(0).map((path) =>
      rm(path, { force: true, recursive: true }),
    ),
  );
});

describe("embedded character bundle verifier", () => {
  it("exports the embedded verifier", () => {
    expect(verifier.verifyEmbeddedBuild).toBeTypeOf("function");
  });

  it("accepts exactly the stable browser artifacts and matching reference", async () => {
    const fixture = await createFixture();

    const result = await verifier.verifyEmbeddedBuild(
      fixture.output,
      fixture.reference,
    );

    expect(result).toEqual({ files: 3 });
  });

  it.each([
    ["unexpected file", async (fixture) => writeFile(join(fixture.output, ".DS_Store"), "metadata")],
    ["source map", async (fixture) => writeFile(join(fixture.output, "assets/character.js.map"), "{}")],
    ["absolute URL", async (fixture) => writeFile(join(fixture.output, "production.html"), '<script src="/assets/character.js"></script>')],
    ["remote URL", async (fixture) => writeFile(join(fixture.output, "assets/character.js"), 'fetch("https://example.com")')],
    ["escaped remote URL", async (fixture) => writeFile(join(fixture.output, "assets/character.js"), 'fetch("https\\x3a//example.com")')],
    ["development controls", async (fixture) => writeFile(join(fixture.output, "production.html"), '<div id="controls"></div>')],
    ["missing CSP", async (fixture) => writeFile(join(fixture.output, "production.html"), '<script defer src="./assets/character.js"></script>')],
  ])("rejects a %s", async (_label, mutate) => {
    const fixture = await createFixture();
    await mutate(fixture);

    await expect(
      verifier.verifyEmbeddedBuild(fixture.output),
    ).rejects.toThrow();
  });

  it.each([
    ["module entry", '<link rel="stylesheet" href="./assets/production.css"><script type="module" src="./assets/character.js"></script>'],
    ["script crossorigin", '<link rel="stylesheet" href="./assets/production.css"><script defer crossorigin src="./assets/character.js"></script>'],
    ["stylesheet crossorigin", '<link rel="stylesheet" crossorigin href="./assets/production.css"><script defer src="./assets/character.js"></script>'],
    ["non-deferred entry", '<link rel="stylesheet" href="./assets/production.css"><script src="./assets/character.js"></script>'],
    ["missing entry", '<link rel="stylesheet" href="./assets/production.css">'],
    ["duplicate entry", '<link rel="stylesheet" href="./assets/production.css"><script defer src="./assets/character.js"></script><script defer src="./assets/character.js"></script>'],
    ["inline entry", '<link rel="stylesheet" href="./assets/production.css"><script defer>globalThis.desktopPetCharacter={}</script>'],
  ])("rejects a %s", async (_label, executableHtml) => {
    const fixture = await createFixture();
    await writeFile(
      join(fixture.output, "production.html"),
      `<meta http-equiv="Content-Security-Policy" content="${validPolicy}">${executableHtml}`,
    );

    await expect(
      verifier.verifyEmbeddedBuild(fixture.output),
    ).rejects.toThrow("file-compatible");
  });

  it("rejects a symlink", async () => {
    const fixture = await createFixture();
    await symlink(
      join(fixture.output, "assets/character.js"),
      join(fixture.output, "linked.js"),
    );

    await expect(
      verifier.verifyEmbeddedBuild(fixture.output),
    ).rejects.toThrow("symlink");
  });

  it.each([
    [
      "commented-out policy",
      `<!-- <meta http-equiv="Content-Security-Policy" content="${validPolicy}"> -->${executableTags}`,
    ],
    ["policy text outside meta", `<p hidden>${validPolicy}</p>${executableTags}`],
    [
      "duplicate active policies",
      `<meta http-equiv="Content-Security-Policy" content="${validPolicy}"><meta http-equiv="Content-Security-Policy" content="${validPolicy}">${executableTags}`,
    ],
    [
      "widened policy directive",
      `<meta http-equiv="Content-Security-Policy" content="${validPolicy.replace("script-src 'self'", "script-src 'self' 'unsafe-inline'")}">${executableTags}`,
    ],
    [
      "missing texture blob permission",
      `<meta http-equiv="Content-Security-Policy" content="${validPolicy.replace("connect-src 'self' blob: desktop-pet-asset:", "connect-src 'self' desktop-pet-asset:")}">${executableTags}`,
    ],
    [
      "widened connection policy",
      `<meta http-equiv="Content-Security-Policy" content="${validPolicy.replace("connect-src 'self' blob: desktop-pet-asset:", "connect-src 'self' blob: desktop-pet-asset: https:")}">${executableTags}`,
    ],
  ])("rejects %s", async (_label, html) => {
    const fixture = await createFixture();
    await writeFile(join(fixture.output, "production.html"), html);

    await expect(
      verifier.verifyEmbeddedBuild(fixture.output),
    ).rejects.toThrow("CSP");
  });

  it("rejects output that differs from the tracked reference", async () => {
    const fixture = await createFixture();
    await writeFile(join(fixture.reference, "assets/character.js"), "export{const stale=true};");

    await expect(
      verifier.verifyEmbeddedBuild(fixture.output, fixture.reference),
    ).rejects.toThrow("does not match reference");
  });
});

async function createFixture() {
  const root = await mkdtemp(join(tmpdir(), "desktop-pet-embedded-verifier-"));
  temporaryDirectories.push(root);
  const output = join(root, "output");
  const reference = join(root, "reference");
  await mkdir(join(output, "assets"), { recursive: true });
  await writeFile(
    join(output, "production.html"),
    `<meta http-equiv="Content-Security-Policy" content="${validPolicy}">${executableTags}`,
  );
  await writeFile(join(output, "assets/production.css"), "html{background:transparent}");
  await writeFile(join(output, "assets/character.js"), "globalThis.character=true;");
  await cp(output, reference, { recursive: true });
  return { output, reference };
}
