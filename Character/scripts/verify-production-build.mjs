import { createHash } from "node:crypto";
import { readFile, readdir } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import { basename, extname, join, relative, resolve, sep } from "node:path";

const manifest = JSON.parse(
  await readFile(new URL("../asset-manifest.json", import.meta.url), "utf8"),
);
const EXPECTED_MODELS = manifest.avatars.map(({ path }) => path);
const EXPECTED_MOTIONS = manifest.motions
  .filter(({ availability }) => availability === "production")
  .map(({ path }) => path);
const EXPECTED_STATIC_FILES = new Set([
  "production.html",
  ...EXPECTED_MODELS,
  ...EXPECTED_MOTIONS,
]);
const CHARACTER_SCRIPT = /^assets\/character(?:-[A-Za-z0-9_-]+)?\.js$/;
const PRODUCTION_STYLE = /^assets\/production(?:-[A-Za-z0-9_-]+)?\.css$/;
const TEXT_EXTENSIONS = new Set([".css", ".html", ".js", ".json", ".txt"]);
const INERT_JAVASCRIPT_REMOTE_REFERENCES = [
  /document\.createElementNS\(\s*(["'`])http:\/\/www\.w3\.org\/1999\/xhtml\1\s*,/g,
  /acceptLicenseUrls\s*=\s*[^,;\n]{0,120}?\?\?\s*\[\s*(["'`])https:\/\/vrm\.dev\/licenses\/1\.0\/\1\s*\]/g,
  /\/\/ http:\/\/hacksoflife\.blogspot\.ch\/2009\/11\/per-pixel-tangent-space-normal-mapping\.html/g,
];
export const REQUIRED_CSP_DIRECTIVES = [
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
];

export async function verifyProductionBuild(
  outputDirectory,
  publicDirectory = fileURLToPath(new URL("../public/", import.meta.url)),
) {
  const output = resolve(outputDirectory);
  const publicRoot = resolve(publicDirectory);
  const files = await listCharacterBuildFiles(output);
  const errors = [];

  if (!files.includes("production.html")) {
    errors.push("production.html is missing");
  }

  for (const path of files) {
    if (
      !EXPECTED_STATIC_FILES.has(path) &&
      !CHARACTER_SCRIPT.test(path) &&
      !PRODUCTION_STYLE.test(path)
    ) {
      errors.push(`${path}: unexpected file`);
    }
  }

  await validateCharacterWebFiles(output, files, errors);
  if (files.includes("production.html")) {
    const html = await readFile(join(output, "production.html"), "utf8");
    validateCSPMeta(html, errors);
  }

  const actualModels = files.filter((path) => path.startsWith("models/"));
  const actualMotions = files.filter((path) => EXPECTED_MOTIONS.includes(path));
  const characterScripts = files.filter((path) => CHARACTER_SCRIPT.test(path));
  const productionStyles = files.filter((path) => PRODUCTION_STYLE.test(path));
  compareExactPaths("models", actualModels, EXPECTED_MODELS, errors);
  compareExactPaths("motions", actualMotions, EXPECTED_MOTIONS, errors);
  if (characterScripts.length !== 1) {
    errors.push("assets: expected exactly one character JavaScript file");
  }
  if (productionStyles.length !== 1) {
    errors.push("assets: expected exactly one production CSS file");
  }
  for (const path of [...EXPECTED_MODELS, ...EXPECTED_MOTIONS]) {
    if (!files.includes(path)) {
      continue;
    }
    const outputHash = await sha256(join(output, ...path.split("/")));
    const publicHash = await sha256(join(publicRoot, ...path.split("/")));
    if (outputHash !== publicHash) {
      errors.push(`${path}: hash does not match public`);
    }
  }

  if (errors.length > 0) {
    throw new Error(`Production character bundle verification failed:\n${errors.sort().join("\n")}`);
  }
  return {
    files: files.length,
    models: actualModels.length,
    motions: actualMotions.length,
  };
}

export async function validateCharacterWebFiles(outputDirectory, files, errors) {
  const output = resolve(outputDirectory);
  for (const path of files) {
    const parts = path.split("/");
    const name = basename(path);
    if (parts.includes("node_modules")) {
      errors.push(`${path}: node_modules is forbidden`);
    }
    if (extname(name) === ".ts") {
      errors.push(`${path}: TypeScript is forbidden`);
    }
    if (name.endsWith(".map")) {
      errors.push(`${path}: source maps are forbidden`);
    }
    if (/(?:^|\.)test\.|(?:^|\.)spec\./i.test(name)) {
      errors.push(`${path}: tests are forbidden`);
    }
    if (name === "index.html") {
      errors.push(`${path}: development HTML is forbidden`);
    }

    if (TEXT_EXTENSIONS.has(extname(name))) {
      const content = await readFile(join(output, ...parts), "utf8");
      const remotelyScannable = extname(name) === ".js"
        ? runtimeEquivalentJavaScript(stripKnownInertReferences(content))
        : content;
      if (/https?:|localhost/i.test(remotelyScannable)) {
        errors.push(`${path}: remote or localhost URL is forbidden`);
      }
      if (/id=["'](?:controls|motions|avatar)["']|\/src\/main\.ts/i.test(content)) {
        errors.push(`${path}: development controls are forbidden`);
      }
      if (extname(name) === ".html") {
        validateHtmlUrls(path, content, errors);
        validateFileCompatibleEntry(path, content, errors);
      } else if (extname(name) === ".css") {
        validateCssUrls(path, content, errors);
      }
    }
  }
}

export function validateCSPMeta(html, errors) {
  const activeHtml = html.replace(/<!--[\s\S]*?-->/g, "");
  const policies = [];
  for (const match of activeHtml.matchAll(/<meta\b[^>]*>/gi)) {
    const attributes = parseAttributes(match[0]);
    if (attributes === null) {
      errors.push("production.html: CSP meta contains duplicate attributes");
      continue;
    }
    if (attributes.get("http-equiv")?.trim().toLowerCase() === "content-security-policy") {
      policies.push(attributes.get("content"));
    }
  }

  if (policies.length !== 1 || policies[0] === undefined) {
    errors.push("production.html: expected exactly one active CSP meta policy");
    return;
  }

  const actual = normalizePolicy(policies[0]);
  const expected = [...REQUIRED_CSP_DIRECTIVES].sort();
  if (actual === null || JSON.stringify(actual) !== JSON.stringify(expected)) {
    errors.push("production.html: active CSP policy does not match the required directives");
  }
}

function parseAttributes(tag) {
  const attributes = new Map();
  const pattern = /\b([^\s=/>]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))/g;
  for (const match of tag.matchAll(pattern)) {
    const name = match[1].toLowerCase();
    if (attributes.has(name)) {
      return null;
    }
    attributes.set(name, match[2] ?? match[3] ?? match[4]);
  }
  return attributes;
}

function normalizePolicy(policy) {
  const directives = [];
  const names = new Set();
  for (const rawDirective of policy.split(";")) {
    const normalized = rawDirective.trim().replace(/\s+/g, " ");
    if (normalized.length === 0) {
      continue;
    }
    const separator = normalized.indexOf(" ");
    const name = (
      separator === -1 ? normalized : normalized.slice(0, separator)
    ).toLowerCase();
    if (names.has(name)) {
      return null;
    }
    names.add(name);
    directives.push(separator === -1 ? name : `${name}${normalized.slice(separator)}`);
  }
  return directives.sort();
}

function validateFileCompatibleEntry(path, content, errors) {
  const activeHtml = content.replace(/<!--[\s\S]*?-->/g, "");
  const scripts = [...activeHtml.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script\s*>/gi)];
  const script = scripts.length === 1
    ? parseTagAttributes(scripts[0][0].match(/^<script\b[^>]*>/i)?.[0], "script")
    : null;
  const expectedScript = script !== null
    && script.size === 2
    && script.get("defer") === null
    && CHARACTER_SCRIPT.test(stripRelativePrefix(script.get("src")));

  const stylesheets = [];
  for (const match of activeHtml.matchAll(/<link\b[^>]*>/gi)) {
    const attributes = parseTagAttributes(match[0], "link");
    if (attributes?.get("rel")?.toLowerCase() === "stylesheet") {
      stylesheets.push(attributes);
    }
  }
  const stylesheet = stylesheets.length === 1 ? stylesheets[0] : null;
  const expectedStylesheet = stylesheet !== null
    && stylesheet.size === 2
    && PRODUCTION_STYLE.test(stripRelativePrefix(stylesheet.get("href")));

  if (
    scripts.length !== 1
    || scripts[0][1].trim().length !== 0
    || !expectedScript
    || !expectedStylesheet
  ) {
    errors.push(
      `${path}: expected exactly one file-compatible deferred script and stylesheet`,
    );
  }
}

function parseTagAttributes(tag, tagName) {
  if (tag === undefined) {
    return null;
  }
  let source = tag.slice(tagName.length + 1, -1);
  const attributes = new Map();
  const attribute = /^\s+([^\s=/>]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+)))?/;
  while (source.length > 0) {
    const match = source.match(attribute);
    if (match === null) {
      return source.trim().length === 0 ? attributes : null;
    }
    const name = match[1].toLowerCase();
    if (attributes.has(name)) {
      return null;
    }
    const hasValue = match[2] !== undefined
      || match[3] !== undefined
      || match[4] !== undefined;
    attributes.set(name, hasValue ? match[2] ?? match[3] ?? match[4] : null);
    source = source.slice(match[0].length);
  }
  return attributes;
}

function stripRelativePrefix(value) {
  return typeof value === "string" && value.startsWith("./")
    ? value.slice(2)
    : "";
}

function stripKnownInertReferences(content) {
  let result = content;
  for (const pattern of INERT_JAVASCRIPT_REMOTE_REFERENCES) {
    result = result.replace(pattern, (match) =>
      match.replace(/https?:\/\/[^"'`\s]+/, "inert-reference")
    );
  }
  return result;
}

function runtimeEquivalentJavaScript(content) {
  return content
    .replace(/\\u\{([0-9a-f]{1,6})\}/gi, (_match, digits) =>
      safeCodePoint(digits)
    )
    .replace(/\\u([0-9a-f]{4})/gi, (_match, digits) =>
      safeCodePoint(digits)
    )
    .replace(/\\x([0-9a-f]{2})/gi, (_match, digits) =>
      safeCodePoint(digits)
    );
}

function safeCodePoint(hexadecimal) {
  const value = Number.parseInt(hexadecimal, 16);
  return value <= 0x10ffff ? String.fromCodePoint(value) : "";
}

export async function listCharacterBuildFiles(root) {
  const result = [];
  async function visit(directory) {
    const entries = await readdir(directory, { withFileTypes: true });
    entries.sort((left, right) => left.name.localeCompare(right.name));
    for (const entry of entries) {
      const path = join(directory, entry.name);
      if (entry.isSymbolicLink()) {
        throw new Error(`Production character bundle contains a symlink: ${path}`);
      }
      if (entry.isDirectory()) {
        await visit(path);
      } else if (entry.isFile()) {
        result.push(relative(root, path).split(sep).join("/"));
      }
    }
  }
  await visit(root);
  return result.sort();
}

function compareExactPaths(label, actual, expected, errors) {
  const sortedActual = [...actual].sort();
  const sortedExpected = [...expected].sort();
  if (JSON.stringify(sortedActual) !== JSON.stringify(sortedExpected)) {
    errors.push(`${label}: expected exactly ${sortedExpected.join(", ")}`);
  }
}

function validateHtmlUrls(path, content, errors) {
  for (const match of content.matchAll(/\b(?:src|href)=["']([^"']+)["']/gi)) {
    validateRelativeUrl(path, match[1], errors);
  }
}

function validateCssUrls(path, content, errors) {
  for (const match of content.matchAll(/url\(\s*["']?([^"')]+)["']?\s*\)/gi)) {
    validateRelativeUrl(path, match[1], errors);
  }
}

function validateRelativeUrl(path, value, errors) {
  if (
    value.startsWith("#") ||
    value.startsWith("/") ||
    value.startsWith("\\") ||
    /^[a-z][a-z0-9+.-]*:/i.test(value) ||
    value.startsWith("//")
  ) {
    errors.push(`${path}: URL must be relative (${value})`);
  }
}

async function sha256(path) {
  return createHash("sha256").update(await readFile(path)).digest("hex");
}

const invokedPath = process.argv[1] === undefined ? "" : resolve(process.argv[1]);
if (invokedPath === fileURLToPath(import.meta.url)) {
  const output = process.argv[2] ?? "dist-production";
  try {
    const result = await verifyProductionBuild(output);
    console.log(
      `Verified production character bundle: ${result.models} models, ${result.motions} motions, ${result.files} files.`,
    );
  } catch (error) {
    console.error(error instanceof Error ? error.message : String(error));
    process.exitCode = 1;
  }
}
