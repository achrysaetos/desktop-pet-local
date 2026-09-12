import {
  Box3,
  Clock,
  DirectionalLight,
  HemisphereLight,
  PerspectiveCamera,
  Scene,
  SRGBColorSpace,
  WebGLRenderer,
} from "three";
import type { VRM } from "@pixiv/three-vrm";

import { pixelRatioCapFor } from "./adaptiveFrameLoop";
import { framePerspectiveCamera } from "./cameraFrame";
import type { CharacterScale } from "./protocol";

const CAMERA_FOV = 30;
const MAX_FRAME_DELTA = 0.1;

export class CharacterRenderer {
  public readonly scene = new Scene();

  private readonly camera = new PerspectiveCamera(CAMERA_FOV, 1, 0.01, 100);
  private readonly renderer: WebGLRenderer;
  private readonly clock = new Clock();
  private avatarBounds: Box3 | null = null;
  private updateFrame: ((delta: number) => void) | null = null;
  private disposed = false;

  public constructor(private readonly container: HTMLElement) {
    this.scene.background = null;
    this.scene.add(new HemisphereLight(0xffffff, 0x444444, 2));

    const keyLight = new DirectionalLight(0xffffff, Math.PI);
    keyLight.position.set(1, 1, 1).normalize();
    this.scene.add(keyLight);

    this.renderer = new WebGLRenderer({
      alpha: true,
      antialias: true,
      powerPreference: "low-power",
    });
    this.renderer.outputColorSpace = SRGBColorSpace;
    this.renderer.setClearColor(0x000000, 0);
    this.renderer.setPixelRatio(pixelRatioCapFor("medium", window.devicePixelRatio));
    this.renderer.domElement.className = "character-canvas";
    this.renderer.domElement.setAttribute("aria-label", "Animated VRM avatar");
    this.container.append(this.renderer.domElement);

    this.resize();
    window.addEventListener("resize", this.resize);
  }

  public start(updateFrame: (delta: number) => void): void {
    if (this.disposed) {
      return;
    }

    this.updateFrame = updateFrame;
    this.clock.start();
    this.renderer.setAnimationLoop(() => {
      const delta = Math.min(this.clock.getDelta(), MAX_FRAME_DELTA);
      this.updateFrame?.(delta);
      this.render();
    });
  }

  public get canvas(): HTMLCanvasElement {
    return this.renderer.domElement;
  }

  public setScale(scale: CharacterScale): void {
    this.renderer.setPixelRatio(pixelRatioCapFor(scale, window.devicePixelRatio));
    this.resize();
  }

  public render(): void {
    if (!this.disposed) {
      this.renderer.render(this.scene, this.camera);
    }
  }

  public frameAvatar(vrm: VRM): void {
    vrm.scene.updateMatrixWorld(true);
    const bounds = new Box3().setFromObject(vrm.scene);
    framePerspectiveCamera(this.camera, bounds);
    this.avatarBounds = bounds;
  }

  public reframe(): void {
    if (this.avatarBounds === null) {
      this.camera.updateProjectionMatrix();
    } else {
      framePerspectiveCamera(this.camera, this.avatarBounds);
    }
  }

  public dispose(): void {
    if (this.disposed) {
      return;
    }

    this.disposed = true;
    this.avatarBounds = null;
    this.updateFrame = null;
    this.renderer.setAnimationLoop(null);
    window.removeEventListener("resize", this.resize);
    this.renderer.renderLists.dispose();
    this.renderer.dispose();
    this.renderer.forceContextLoss();
    this.renderer.domElement.remove();
  }

  private readonly resize = (): void => {
    const width = Math.max(1, this.container.clientWidth);
    const height = Math.max(1, this.container.clientHeight);
    this.camera.aspect = width / height;
    this.renderer.setSize(width, height, false);
    if (this.avatarBounds === null) {
      this.camera.updateProjectionMatrix();
    } else {
      framePerspectiveCamera(this.camera, this.avatarBounds);
    }
  };
}
