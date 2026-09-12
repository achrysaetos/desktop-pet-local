import { AmbientScheduler } from "./ambientScheduler";
import { AnimationController } from "./animationController";
import { AssetRepository, createAssetLoader } from "./assetRepository";
import { BehaviorDirector } from "./behaviorDirector";
import {
  ProductionCharacterRuntime,
  type NativeNotifier,
} from "./characterRuntime";
import { CharacterRenderer } from "./characterRenderer";
import { THREE_VRM_PLAYBACK } from "./threeVrmPlayback";
import {
  VrmBehaviorApplicator,
  type BehaviorMotionPort,
} from "./vrmBehaviorApplicator";

export function createProductionCharacterRuntime(
  container: HTMLElement,
  baseUrl: string,
  nativeNotify: NativeNotifier,
): ProductionCharacterRuntime {
  const renderer = new CharacterRenderer(container);
  const repository = new AssetRepository(createAssetLoader(), baseUrl);
  let controller: AnimationController;
  const motionPort: BehaviorMotionPort = {
    playReaction: (id, lifecycle) => controller.requestMotion(id, lifecycle),
    cancelReaction: () => controller.cancelOneShot(),
  };
  const applicator = new VrmBehaviorApplicator(motionPort);
  const ambient = new AmbientScheduler(
    { nowMilliseconds: () => performance.now() },
    Math.random,
  );
  let runtime: ProductionCharacterRuntime | null = null;
  const director = new BehaviorDirector(applicator, {
    clock: { nowMilliseconds: () => performance.now() },
    random: Math.random,
  });
  controller = new AnimationController({
    scene: renderer.scene,
    assets: repository,
    adapters: THREE_VRM_PLAYBACK,
    applyBehavior: (vrm) => applicator.applyTo(vrm),
    preflightAvatar: (vrm) => renderer.frameAvatar(vrm),
    onTransitionStarted: () => runtime?.noteAnimationTransition(),
  });

  runtime = new ProductionCharacterRuntime({
    ambient,
    director,
    nativeNotify,
    page: document,
    playback: controller,
    view: renderer,
  });
  return runtime;
}
