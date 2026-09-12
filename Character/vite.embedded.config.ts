import { defineConfig } from "vite";
import { classicFileEntryPlugin } from "./vite.file-entry.ts";

export default defineConfig({
  base: "./",
  plugins: [classicFileEntryPlugin],
  publicDir: false,
  build: {
    assetsInlineLimit: 0,
    chunkSizeWarningLimit: 1_000,
    copyPublicDir: false,
    emptyOutDir: true,
    outDir: "Embedded",
    sourcemap: false,
    target: "es2022",
    rolldownOptions: {
      input: "production.html",
      output: {
        assetFileNames: "assets/[name][extname]",
        chunkFileNames: "assets/[name].js",
        entryFileNames: "assets/character.js",
      },
    },
  },
});
