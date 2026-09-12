import { copyFile, mkdir } from "node:fs/promises";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { defineConfig } from "vite";
import { loadManifest, productionAssetPaths } from "./scripts/sync-asset-manifest.mjs";
import { classicFileEntryPlugin } from "./vite.file-entry.ts";

const characterDirectory = fileURLToPath(new URL(".", import.meta.url));

function productionCatalogAssetsPlugin() {
  const assets = productionAssetPaths(loadManifest());
  return {
    name: "production-catalog-assets",
    async writeBundle(outputOptions: { dir?: string }) {
      const outputDirectory = resolve(characterDirectory, outputOptions.dir ?? "dist-production");
      await Promise.all(assets.map(async (assetPath) => {
        const destination = resolve(outputDirectory, assetPath);
        await mkdir(dirname(destination), { recursive: true });
        await copyFile(resolve(characterDirectory, "public", assetPath), destination);
      }));
    },
  };
}

export default defineConfig({
  base: "./",
  publicDir: false,
  plugins: [classicFileEntryPlugin, productionCatalogAssetsPlugin()],
  build: {
    assetsInlineLimit: 0,
    chunkSizeWarningLimit: 1_000,
    copyPublicDir: false,
    emptyOutDir: true,
    outDir: "dist-production",
    sourcemap: false,
    target: "es2022",
    rolldownOptions: {
      input: "production.html",
      output: {
        assetFileNames: "assets/[name]-[hash][extname]",
        chunkFileNames: "assets/[name]-[hash].js",
        entryFileNames: "assets/character-[hash].js",
      },
    },
  },
});
