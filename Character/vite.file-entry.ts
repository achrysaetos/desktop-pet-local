import type { Plugin } from "vite";

export function classicFileEntry(html: string): string {
  const moduleEntry =
    /<script type="module"(?: crossorigin)? src=("[^"\n]+")><\/script>/g;

  if ([...html.matchAll(moduleEntry)].length !== 1) {
    throw new Error("Vite did not emit the expected single module entry");
  }

  return html
    .replace(moduleEntry, '<script defer src=$1></script>')
    .replace(
      /(<link rel="stylesheet") crossorigin( href="\.\/[^"\n]+">)/g,
      "$1$2",
    );
}

export const classicFileEntryPlugin: Plugin = {
  name: "desktop-pet-classic-file-entry",
  apply: "build",
  transformIndexHtml: {
    order: "post",
    handler: classicFileEntry,
  },
};
