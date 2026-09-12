import { describe, expect, it } from "vitest";

import { classicFileEntry } from "./vite.file-entry.ts";

describe("classic file entry", () => {
  it("rewrites the generated module entry and removes CORS attributes", () => {
    const html = [
      '<script type="module" crossorigin src="./assets/character.js"></script>',
      '<link rel="stylesheet" crossorigin href="./assets/production.css">',
    ].join("");

    expect(classicFileEntry(html)).toBe([
      '<script defer src="./assets/character.js"></script>',
      '<link rel="stylesheet" href="./assets/production.css">',
    ].join(""));
  });

  it("fails closed when Vite does not emit exactly one expected entry", () => {
    expect(() => classicFileEntry("<main></main>")).toThrow(
      "Vite did not emit the expected single module entry",
    );
    const entry =
      '<script type="module" src="./assets/character.js"></script>';
    expect(() => classicFileEntry(entry + entry)).toThrow(
      "Vite did not emit the expected single module entry",
    );
  });
});
