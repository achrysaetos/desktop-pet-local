import { access, readFile } from "node:fs/promises";
import { describe, expect, it } from "vitest";
import manifest from "../asset-manifest.json" with { type: "json" };
import { renderArtifacts } from "./sync-asset-manifest.mjs";

const root = new URL("../", import.meta.url);

describe("production character build contract", () => {
  it("does not retain the retired legacy motion source root", async () => {
    const retiredMotionRoot = ["public", "motions", ""].join("/");
    await expect(
      access(new URL(retiredMotionRoot, root)),
    ).rejects.toMatchObject({ code: "ENOENT" });
  });

  it("uses a production-only HTML entry with the exact CSP and no controls", async () => {
    const html = await readFile(new URL("production.html", root), "utf8");
    expect(html).toContain("default-src 'none'");
    expect(html).toContain("script-src 'self'");
    expect(html).toContain("style-src 'self'");
    expect(html).toContain("connect-src 'self' blob: desktop-pet-asset:");
    expect(html).toContain("img-src 'self' blob: data:");
    expect(html).toContain("font-src 'none'");
    expect(html).toContain("media-src 'none'");
    expect(html).toContain("object-src 'none'");
    expect(html).toContain("frame-src 'none'");
    expect(html).toContain("worker-src 'none'");
    expect(html).toContain("base-uri 'none'");
    expect(html).toContain("form-action 'none'");
    expect(html).toContain('src="/src/production.ts"');
    expect(html).toContain('id="fallback"');
    expect(html).not.toContain('id="controls"');
    expect(html).not.toContain("/src/main.ts");
  });

  it("exposes only the four-method desktopPetCharacter API and strict native envelopes", async () => {
    const source = await readFile(new URL("src/production.ts", root), "utf8");
    const runtimeSource = await readFile(new URL("src/characterRuntime.ts", root), "utf8");
    expect(source).toContain("globalThis.desktopPetCharacter =");
    expect(source).toContain("setSnapshot:");
    expect(source).toContain("dispatchEvent:");
    expect(source).toContain("setPointer:");
    expect(source).toContain("dispose:");
    expect(source).toContain('messageHandlers?.desktopPetCharacter');
    expect(source).toContain('kind: "ready"');
    expect(source).toContain('kind: "loadFailed"');
    expect(source).toContain('kind: "contextLost"');
    expect(source).toContain('kind: "contextRestored"');
    expect(source).not.toContain('kind: "reactionCompleted"');
    expect(source.indexOf("globalThis.desktopPetCharacter =")).toBeLessThan(
      source.lastIndexOf('postNative({ kind: "ready"'),
    );
    expect(source).toContain(
      'if (runtime !== null) {\n  postNative({ kind: "ready"',
    );
    expect(runtimeSource).not.toContain('nativeNotify("ready")');
  });

  it("provides native-loaded Vite scripts and production verification", async () => {
    const packageJson = JSON.parse(await readFile(new URL("package.json", root), "utf8"));
    expect(packageJson.scripts.test).toBe("vitest run");
    expect(packageJson.scripts.build).toBe("npm run typecheck && vite build");
    expect(packageJson.scripts["build:production"]).toContain("--configLoader native");
    expect(packageJson.scripts["verify:production"]).toContain("verify-production-build.mjs");

    const config = await readFile(new URL("vite.production.config.ts", root), "utf8");
    expect(config).toContain('base: "./"');
    expect(config).toContain('input: "production.html"');
    expect(config).toContain("sourcemap: false");
    expect(config).toContain("rolldownOptions:");
    expect(config).not.toContain("rollupOptions:");
    expect(config).not.toContain("scrubForbiddenOutputLiterals");
    expect(config).not.toContain("replaceAll");
    expect(config).toContain('import { classicFileEntryPlugin } from "./vite.file-entry.ts"');
    expect(config).toContain("publicDir: false");
    expect(config).toContain("copyPublicDir: false");
    expect(config).toContain("plugins: [classicFileEntryPlugin, productionCatalogAssetsPlugin()]");

  });

  it("defines a stable embedded renderer build independent of public assets", async () => {
    const packageJson = JSON.parse(await readFile(new URL("package.json", root), "utf8"));
    expect(packageJson.scripts["sync:embedded"]).toContain("vite.embedded.config.ts");
    expect(packageJson.scripts["verify:embedded"]).toContain("verify-embedded-build.mjs");
    expect(packageJson.scripts["check:embedded"]).toContain("check-embedded-build.mjs");
    expect(packageJson.scripts.check).toContain("check:embedded");

    const config = await readFile(
      new URL("vite.embedded.config.ts", root),
      "utf8",
    ).catch(() => "");
    expect(config).toContain('base: "./"');
    expect(config).toContain("publicDir: false");
    expect(config).toContain("copyPublicDir: false");
    expect(config).toContain("sourcemap: false");
    expect(config).toContain('entryFileNames: "assets/character.js"');
    expect(config).toContain('assetFileNames: "assets/[name][extname]"');
    expect(config).toContain('import { classicFileEntryPlugin } from "./vite.file-entry.ts"');
    expect(config).toContain("plugins: [classicFileEntryPlugin]");
  });

  it("checks embedded freshness in a temporary directory with pinned tools", async () => {
    const checker = await readFile(
      new URL("scripts/check-embedded-build.mjs", root),
      "utf8",
    ).catch(() => "");
    expect(checker).toContain("mkdtemp");
    expect(checker).toContain("process.execPath");
    expect(checker).toContain("node_modules/typescript/bin/tsc");
    expect(checker).toContain("node_modules/vite/bin/vite.js");
    expect(checker).toContain("verifyEmbeddedBuild");
    expect(checker).toContain("finally");
    expect(checker).toContain("recursive: true");
    expect(checker).not.toMatch(/npm install|npm ci|npx|curl|wget/);
  });

  it("stages exact Xcode resources without a JavaScript toolchain", async () => {
    const builder = await readFile(
      new URL("scripts/build-xcode-resources.sh", root),
      "utf8",
    );
    const inputs = await readFile(
      new URL("XcodeCharacterInputs.xcfilelist", root),
      "utf8",
    );
    const outputs = await readFile(
      new URL("XcodeCharacterOutputs.xcfilelist", root),
      "utf8",
    ).catch(() => "");
    const project = await readFile(
      new URL("../DesktopPet.xcodeproj/project.pbxproj", root),
      "utf8",
    );

    expect(builder).not.toContain("node_modules");
    expect(builder).not.toMatch(/(?:^|\n)\s*(?:node|npm|npx|tsc|vite|curl|wget)\b/im);
    expect(builder).not.toContain("--configLoader");
    expect(builder).toContain("cmp -s");
    expect(builder).toContain("Unexpected character resource inventory");
    const artifacts = renderArtifacts(manifest, "unused-by-xcode-file-lists");
    expect(inputs).toBe(artifacts.xcodeInputs);
    expect(outputs).toBe(artifacts.xcodeOutputs);
    expect(project).toContain("XcodeCharacterOutputs.xcfilelist");
    expect(project).toContain("ENABLE_USER_SCRIPT_SANDBOXING = YES");
    expect(project).not.toContain("desktop-pet-character.stamp");
  });
});
