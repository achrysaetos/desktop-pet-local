import "./production.css";

import { runtimeAssetBaseUrl } from "./assetRepository";
import type { NativeNotifier } from "./characterRuntime";
import { createProductionCharacterRuntime } from "./productionCharacterRuntime";

interface DesktopPetCharacterApi {
  setSnapshot(value: unknown): Promise<boolean>;
  dispatchEvent(value: unknown): boolean;
  setPointer(value: unknown): boolean;
  dispose(): void;
}

type NativeEnvelope =
  | { kind: "ready"; runtimeID: string; protocolVersion: 3 }
  | {
      kind: "loadFailed";
      category: "asset" | "bootstrap" | "protocol" | "runtime" | "webgl" | "unknown";
      diagnostic: string;
    }
  | { kind: "contextLost" }
  | { kind: "contextRestored" };

declare global {
  var desktopPetCharacter: DesktopPetCharacterApi;

  interface Window {
    webkit?: {
      messageHandlers?: {
        desktopPetCharacter?: {
          postMessage(message: NativeEnvelope): void;
        };
      };
    };
  }
}

const viewport = document.getElementById("viewport");
const fallback = document.getElementById("fallback");
const runtimeID = crypto.randomUUID();

function postNative(message: NativeEnvelope): void {
  window.webkit?.messageHandlers?.desktopPetCharacter?.postMessage(message);
}

const nativeNotify: NativeNotifier = (callback, detail) => {
  switch (callback) {
    case "ready":
      postNative({ kind: "ready", runtimeID, protocolVersion: 3 });
      break;
    case "loadFailed":
      postNative({
        kind: "loadFailed",
        category: "asset",
        diagnostic: "Character asset loading failed.",
      });
      break;
    case "contextLost":
      postNative({ kind: "contextLost" });
      break;
    case "contextRestored":
      postNative({ kind: "contextRestored" });
      break;
  }
};

let runtime = null as ReturnType<typeof createProductionCharacterRuntime> | null;
if (viewport instanceof HTMLElement) {
  try {
    runtime = createProductionCharacterRuntime(
      viewport,
      runtimeAssetBaseUrl(window.location.protocol, import.meta.env.BASE_URL),
      nativeNotify,
    );
  } catch {
    if (fallback !== null) {
      fallback.textContent = "Character WebGL initialization failed.";
    }
    postNative({
      kind: "loadFailed",
      category: "webgl",
      diagnostic: "Character WebGL initialization failed.",
    });
  }
} else {
  postNative({
    kind: "loadFailed",
    category: "bootstrap",
    diagnostic: "Character viewport initialization failed.",
  });
}

globalThis.desktopPetCharacter = {
  setSnapshot: (value) => runtime?.setSnapshot(value) ?? Promise.resolve(false),
  dispatchEvent: (value) => runtime?.dispatchEvent(value) ?? false,
  setPointer: (value) => runtime?.setPointer(value) ?? false,
  dispose: () => {
    runtime?.dispose();
    runtime = null;
  },
};

if (runtime !== null) {
  postNative({ kind: "ready", runtimeID, protocolVersion: 3 });
}
