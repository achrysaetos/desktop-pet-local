import { spawn } from "node:child_process";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

import { verifyEmbeddedBuild } from "./verify-embedded-build.mjs";

const characterDirectory = dirname(fileURLToPath(new URL("../package.json", import.meta.url)));
const temporaryDirectory = await mkdtemp(join(tmpdir(), "desktop-pet-embedded-check-"));

try {
  await runPinnedTool("node_modules/typescript/bin/tsc", ["--noEmit"]);
  await runPinnedTool("node_modules/vite/bin/vite.js", [
    "build",
    "--config",
    join(characterDirectory, "vite.embedded.config.ts"),
    "--configLoader",
    "native",
    "--outDir",
    temporaryDirectory,
    "--emptyOutDir",
  ]);
  const result = await verifyEmbeddedBuild(
    temporaryDirectory,
    join(characterDirectory, "Embedded"),
  );
  console.log(`Verified embedded character freshness: ${result.files} files.`);
} finally {
  await rm(temporaryDirectory, { force: true, recursive: true });
}

function runPinnedTool(relativeToolPath, arguments_) {
  return new Promise((resolve, reject) => {
    const child = spawn(
      process.execPath,
      [join(characterDirectory, relativeToolPath), ...arguments_],
      { cwd: characterDirectory, stdio: "inherit" },
    );
    child.once("error", reject);
    child.once("exit", (code, signal) => {
      if (code === 0) {
        resolve();
        return;
      }
      reject(
        new Error(
          signal === null
            ? `${relativeToolPath} exited with status ${String(code)}`
            : `${relativeToolPath} exited from signal ${signal}`,
        ),
      );
    });
  });
}
