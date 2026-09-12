import { execFile } from "node:child_process";
import { mkdtemp, mkdir, readdir, readFile, rm, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { promisify } from "node:util";

import { afterEach, describe, expect, it } from "vitest";
import manifest from "../asset-manifest.json" with { type: "json" };
import { productionAssetPaths } from "./sync-asset-manifest.mjs";

const execFileAsync = promisify(execFile);
const fixtureRoots = [];
const embeddedFiles = [
  "assets/character.js",
  "assets/production.css",
  "production.html",
];
const catalogFiles = productionAssetPaths(manifest);
const expectedFiles = [...embeddedFiles, ...catalogFiles];

afterEach(async () => {
  await Promise.all(fixtureRoots.splice(0).map((root) =>
    rm(root, { force: true, recursive: true })
  ));
});

describe("Xcode character resource staging", () => {
  it("rejects a relative source alias without deleting the source", async () => {
    const fixture = await createFixture();
    const sentinel = join(fixture.character, "source-sentinel.txt");
    await writeFile(sentinel, "source survives");

    const failure = await execFileAsync(
      "/bin/bash",
      [fixture.builder, "./Character"],
      { cwd: fixture.root },
    ).then(() => null, (error) => error);

    await expect(readFile(sentinel, "utf8")).resolves.toBe("source survives");
    expect(failure).toMatchObject({
      stderr: expect.stringContaining("Refusing unsafe Character resource destination"),
    });
  });

  it("rejects the absolute source directory without deleting the source", async () => {
    const fixture = await createFixture();
    const sentinel = join(fixture.character, "source-sentinel.txt");
    await writeFile(sentinel, "source survives");

    const failure = await execFileAsync(
      "/bin/bash",
      [fixture.builder, fixture.character],
    ).then(() => null, (error) => error);

    await expect(readFile(sentinel, "utf8")).resolves.toBe("source survives");
    expect(failure).toMatchObject({
      stderr: expect.stringContaining("Refusing unsafe Character resource destination"),
    });
  });

  it("rejects a source alias through a symlinked parent without deleting the source", async () => {
    const fixture = await createFixture();
    const sentinel = join(fixture.character, "source-sentinel.txt");
    const sourceAlias = join(fixture.root, "source-alias");
    await writeFile(sentinel, "source survives");
    await symlink(".", sourceAlias);

    const failure = await execFileAsync(
      "/bin/bash",
      [fixture.builder, join(sourceAlias, "Character")],
    ).then(() => null, (error) => error);

    await expect(readFile(sentinel, "utf8")).resolves.toBe("source survives");
    expect(failure).toMatchObject({
      stderr: expect.stringContaining("Refusing unsafe Character resource destination"),
    });
  });

  it("rejects a destination inside the source directory", async () => {
    const fixture = await createFixture();
    const destination = join(fixture.character, "Build/Resources/Character");
    await mkdir(dirname(destination), { recursive: true });

    const failure = await execFileAsync(
      "/bin/bash",
      [fixture.builder, destination],
    ).then(() => null, (error) => error);

    expect(failure).toMatchObject({
      stderr: expect.stringContaining("Refusing unsafe Character resource destination"),
    });
  });

  it("rejects a destination that contains the source directory", async () => {
    const fixture = await createFixture({ sourceInsideDestination: true });
    const sentinel = join(fixture.character, "source-sentinel.txt");
    await writeFile(sentinel, "source survives");

    const failure = await execFileAsync(
      "/bin/bash",
      [fixture.builder, fixture.destination],
    ).then(() => null, (error) => error);

    await expect(readFile(sentinel, "utf8")).resolves.toBe("source survives");
    expect(failure).toMatchObject({
      stderr: expect.stringContaining("Refusing unsafe Character resource destination"),
    });
  });

  it("rejects a destination whose parent does not exist", async () => {
    const fixture = await createFixture();
    const missingParent = join(fixture.root, "missing-parent");
    const destination = join(missingParent, "Character");

    const failure = await execFileAsync(
      "/bin/bash",
      [fixture.builder, destination],
    ).then(() => null, (error) => error);

    expect(failure).toMatchObject({
      stderr: expect.stringContaining("Refusing unsafe Character resource destination"),
    });
    await expect(readdir(missingParent)).rejects.toMatchObject({ code: "ENOENT" });
  });

  it("replaces stale regular, symlink, and special entries with the exact bundle", async () => {
    const fixture = await createFixture();
    await writeFile(join(fixture.destination, "stale.txt"), "stale");
    await symlink("production.html", join(fixture.destination, "incidental-link"));
    await execFileAsync("/usr/bin/mkfifo", [join(fixture.destination, "incidental-fifo")]);

    await execFileAsync("/bin/bash", [fixture.builder, fixture.destination]);

    const entries = await listEntries(fixture.destination);
    expect(entries).toEqual([
      "assets/",
      "dances/",
      "models/",
      "motions-v2/",
      ...expectedFiles,
    ].sort());
    expect(entries).not.toContain("motions-v2/Idle Transition.vrma");
    expect(entries).not.toContain("motions-v2/Hand Raising.vrma");
    expect(entries).not.toContain("motions-v2/Victory.vrma");
    expect(entries).not.toContain("dances/Dance A.vrma");
  });

  it("rejects a required source that is a symlink", async () => {
    const fixture = await createFixture();
    const source = join(fixture.character, "Embedded/production.html");
    const external = join(fixture.root, "external.html");
    await writeFile(external, "external");
    await rm(source);
    await symlink(external, source);

    await expect(
      execFileAsync("/bin/bash", [fixture.builder, fixture.destination]),
    ).rejects.toMatchObject({ stderr: expect.stringContaining("production.html") });
  });

  it("rejects generated catalog assets from a different manifest", async () => {
    const fixture = await createFixture();
    await writeFile(
      join(fixture.character, "asset-manifest.json"),
      `${await readFile(join(fixture.character, "asset-manifest.json"), "utf8")}\n`,
    );

    await expect(
      execFileAsync("/bin/bash", [fixture.builder, fixture.destination]),
    ).rejects.toMatchObject({ stderr: expect.stringContaining("manifest hash") });
  });
});

async function createFixture({ sourceInsideDestination = false } = {}) {
  const root = await mkdtemp(join(tmpdir(), "desktop-pet-xcode-staging-test-"));
  fixtureRoots.push(root);
  const destination = join(root, "Build/Contents/Resources/Character");
  const character = sourceInsideDestination
    ? join(destination, "Source/Character")
    : join(root, "Character");
  const builder = join(character, "scripts/build-xcode-resources.sh");
  await mkdir(dirname(builder), { recursive: true });
  await mkdir(destination, { recursive: true });
  await writeFile(
    builder,
    await readFile(new URL("build-xcode-resources.sh", import.meta.url)),
  );
  await mkdir(join(character, "generated"), { recursive: true });
  await writeFile(
    join(character, "asset-manifest.json"),
    await readFile(new URL("../asset-manifest.json", import.meta.url)),
  );
  await writeFile(
    join(character, "generated/catalog-assets.sh"),
    await readFile(new URL("../generated/catalog-assets.sh", import.meta.url)),
  );
  for (const relativePath of expectedFiles) {
    const sourceRoot = embeddedFiles.includes(relativePath)
      ? join(character, "Embedded")
      : join(character, "public");
    const source = join(sourceRoot, relativePath);
    await mkdir(dirname(source), { recursive: true });
    await writeFile(source, `fixture:${relativePath}`);
  }
  return { builder, character, destination, root };
}

async function listEntries(root) {
  const entries = [];
  async function visit(directory, prefix = "") {
    for (const entry of await readdir(directory, { withFileTypes: true })) {
      const relativePath = `${prefix}${entry.name}`;
      if (entry.isDirectory()) {
        entries.push(`${relativePath}/`);
        await visit(join(directory, entry.name), `${relativePath}/`);
      } else {
        entries.push(relativePath);
      }
    }
  }
  await visit(root);
  return entries.sort();
}
