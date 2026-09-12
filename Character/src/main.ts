import "./styles.css";

import {
  AnimationController,
  type ControllerSnapshot,
  type OneShotLifecycle,
} from "./animationController";
import { AssetRepository, createAssetLoader } from "./assetRepository";
import {
  AVATARS,
  isMotionCompatibleWithAvatar,
  MOTIONS,
  motionDefinition,
  type AvatarId,
  type MotionId,
} from "./catalog";
import { CharacterRenderer } from "./characterRenderer";
import { THREE_VRM_PLAYBACK } from "./threeVrmPlayback";

const viewport = requiredElement("viewport", HTMLDivElement);
const avatarSelect = requiredElement("avatar", HTMLSelectElement);
const motionContainer = requiredElement("motions", HTMLDivElement);
const status = requiredElement("status", HTMLOutputElement);
const AUDITION_LIFECYCLE: OneShotLifecycle = {
  started: () => undefined,
  completed: () => undefined,
  cancelled: () => undefined,
};

for (const avatar of AVATARS) {
  const option = document.createElement("option");
  option.value = avatar.id;
  option.textContent = avatar.label;
  avatarSelect.append(option);
}

const motionButtons = new Map<MotionId, HTMLButtonElement>();
for (const motion of MOTIONS) {
  const button = document.createElement("button");
  button.type = "button";
  button.textContent = motion.label;
  button.disabled = true;
  button.setAttribute("aria-pressed", "false");
  motionContainer.append(button);
  motionButtons.set(motion.id, button);
}

let renderer: CharacterRenderer;
try {
  renderer = new CharacterRenderer(viewport);
} catch {
  status.textContent = "WebGL is unavailable; the character cannot be rendered.";
  throw new Error("Unable to create the WebGL renderer");
}

const repository = new AssetRepository(
  createAssetLoader(),
  import.meta.env.BASE_URL,
);
const controller = new AnimationController({
  scene: renderer.scene,
  assets: repository,
  adapters: THREE_VRM_PLAYBACK,
  onStateChange: renderState,
  preflightAvatar: (vrm) => renderer.frameAvatar(vrm),
});

for (const [id, button] of motionButtons) {
  button.addEventListener("click", () => {
    const definition = motionDefinition(id);
    if (definition.role === "persistent") {
      controller.requestMotion(id);
    } else {
      controller.requestMotion(id, AUDITION_LIFECYCLE);
    }
  });
}

avatarSelect.addEventListener("change", () => {
  const id = avatarSelect.value;
  if (!isAvatarId(id)) {
    return;
  }

  void controller.switchAvatar(id).catch(() => {
    renderState(controller.snapshot);
  });
});

renderer.start((delta) => controller.update(delta));
void controller.initialize("female").catch(() => {
  renderState(controller.snapshot);
});

let tornDown = false;
window.addEventListener("pagehide", (event) => {
  if (event.persisted || tornDown) {
    return;
  }
  tornDown = true;
  controller.dispose();
  renderer.dispose();
});

function renderState(snapshot: ControllerSnapshot): void {
  const selectedAvatar = snapshot.requestedAvatar ?? snapshot.avatar ?? "female";
  avatarSelect.value = selectedAvatar;
  avatarSelect.disabled = snapshot.avatar === null;

  for (const [id, button] of motionButtons) {
    button.disabled = snapshot.avatar === null ||
      !isMotionCompatibleWithAvatar(id, snapshot.avatar);
    button.setAttribute("aria-pressed", String(snapshot.motion === id));
  }

  const avatarLabel = labelForAvatar(snapshot.avatar);
  const motionLabel = labelForMotion(snapshot.motion);
  if (snapshot.error !== null) {
    status.textContent = snapshot.avatar === null
      ? `Unable to initialize: ${snapshot.error}`
      : `${snapshot.error}. Continuing ${motionLabel} on ${avatarLabel}.`;
  } else if (snapshot.loading) {
    const requestedLabel = labelForAvatar(snapshot.requestedAvatar);
    status.textContent = snapshot.avatar === null
      ? `Loading ${requestedLabel} and motions…`
      : `Loading ${requestedLabel}… Playing ${motionLabel} on ${avatarLabel}.`;
  } else if (snapshot.avatar !== null && snapshot.motion !== null) {
    status.textContent = `Playing ${motionLabel} on ${avatarLabel}.`;
  } else {
    status.textContent = "Character is not ready.";
  }
}

function labelForAvatar(id: AvatarId | null): string {
  return AVATARS.find((avatar) => avatar.id === id)?.label ?? "avatar";
}

function labelForMotion(id: MotionId | null): string {
  return MOTIONS.find((motion) => motion.id === id)?.label ?? "motion";
}

function isAvatarId(value: string): value is AvatarId {
  return AVATARS.some(({ id }) => id === value);
}

function requiredElement<T extends HTMLElement>(
  id: string,
  constructor: { new (): T },
): T {
  const element = document.getElementById(id);
  if (!(element instanceof constructor)) {
    throw new Error(`Missing required element: ${id}`);
  }
  return element;
}
