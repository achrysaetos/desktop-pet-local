import { readFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import { join, resolve } from "node:path";

import {
  listCharacterBuildFiles,
  validateCSPMeta,
  validateCharacterWebFiles,
} from "./verify-production-build.mjs";

const EXPECTED_FILES = [
  "assets/character.js",
  "assets/production.css",
  "production.html",
];

export async function verifyEmbeddedBuild(outputDirectory, referenceDirectory) {
  const output = resolve(outputDirectory);
  const files = await listCharacterBuildFiles(output);
  const errors = [];

  compareInventory("embedded output", files, errors);
  await validateCharacterWebFiles(output, files, errors);
  if (files.includes("production.html")) {
    const html = await readFile(join(output, "production.html"), "utf8");
    validateCSPMeta(html, errors);
  }

  if (referenceDirectory !== undefined) {
    const reference = resolve(referenceDirectory);
    const referenceFiles = await listCharacterBuildFiles(reference);
    compareInventory("embedded reference", referenceFiles, errors);
    if (samePaths(files, referenceFiles)) {
      for (const path of EXPECTED_FILES) {
        const outputBytes = await readFile(join(output, ...path.split("/")));
        const referenceBytes = await readFile(join(reference, ...path.split("/")));
        if (!outputBytes.equals(referenceBytes)) {
          errors.push(`${path}: does not match reference`);
        }
      }
    }
  }

  if (errors.length > 0) {
    throw new Error(
      `Embedded character bundle verification failed:\n${errors.sort().join("\n")}`,
    );
  }
  return { files: files.length };
}

function compareInventory(label, actual, errors) {
  if (!samePaths(actual, EXPECTED_FILES)) {
    errors.push(`${label}: expected exactly ${EXPECTED_FILES.join(", ")}`);
  }
}

function samePaths(left, right) {
  return JSON.stringify([...left].sort()) === JSON.stringify([...right].sort());
}

const invokedPath = process.argv[1] === undefined ? "" : resolve(process.argv[1]);
if (invokedPath === fileURLToPath(import.meta.url)) {
  const output = process.argv[2] ?? "Embedded";
  try {
    const result = await verifyEmbeddedBuild(output);
    console.log(`Verified embedded character bundle: ${result.files} files.`);
  } catch (error) {
    console.error(error instanceof Error ? error.message : String(error));
    process.exitCode = 1;
  }
}
