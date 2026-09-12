import type {
  AnimationAction,
  AnimationClip,
  AnimationMixer,
  Object3D,
  Scene,
} from "three";
import type { VRM } from "@pixiv/three-vrm";
import type { VRMAnimation } from "@pixiv/three-vrm-animation";

import { LoopOnce, LoopRepeat } from "three";

import {
  PERSISTENT_MOTION_ID,
  isMotionCompatibleWithAvatar,
  motionDefinition,
  motionDefinitionsForAvatar,
  type AvatarId,
  type MotionId,
  type PersistentMotionId,
} from "./catalog";

export type AvatarSwitchResult = "applied" | "superseded";

export interface AnimationAssets {
  loadMotions(): Promise<ReadonlyMap<MotionId, VRMAnimation>>;
  loadAvatar(id: AvatarId): Promise<VRM>;
}

export interface PlaybackAdapters {
  prepareVrm(vrm: VRM): void;
  createMixer(root: Object3D): AnimationMixer;
  createClip(
    id: MotionId,
    animation: VRMAnimation,
    vrm: VRM,
  ): AnimationClip;
  disposeVrm(vrm: VRM): void;
}

export interface ControllerSnapshot {
  avatar: AvatarId | null;
  requestedAvatar: AvatarId | null;
  motion: MotionId | null;
  loading: boolean;
  error: string | null;
}

export interface OneShotLifecycle {
  started(): void;
  completed(): void;
  cancelled(): void;
}

export interface AnimationControllerOptions {
  scene: Scene;
  assets: AnimationAssets;
  adapters: PlaybackAdapters;
  onStateChange?: (snapshot: ControllerSnapshot) => void;
  preflightAvatar?: (vrm: VRM) => void;
  onTransitionStarted?: (motion: MotionId) => void;
  applyBehavior?: (vrm: VRM, delta: number) => void;
}

interface PlaybackBundle {
  vrm: VRM;
  mixer: AnimationMixer;
  clips: ReadonlyMap<MotionId, AnimationClip>;
  actions: ReadonlyMap<MotionId, AnimationAction>;
  finishedListener: (event: { action: AnimationAction }) => void;
}

interface AvatarRequest {
  id: AvatarId;
  promise: Promise<AvatarSwitchResult>;
}

interface ActiveFade {
  source: AnimationAction;
  target: AnimationAction;
  targetId: MotionId;
  remaining: number;
}

interface ActiveOneShot {
  action: AnimationAction;
  generation: number;
  returnTo: PersistentMotionId;
  ownership: OneShotOwnership;
  started: boolean;
}

interface QueuedReturn {
  generation: number;
  motion: PersistentMotionId;
  ownership: OneShotOwnership;
}

interface MotionRequest {
  id: MotionId;
  ownership?: OneShotOwnership;
}

interface OneShotOwnership {
  lifecycle: OneShotLifecycle;
  terminal: boolean;
}

const FADE_DURATION = 0.25;

export class AnimationController {
  private state: ControllerSnapshot = {
    avatar: null,
    requestedAvatar: null,
    motion: null,
    loading: false,
    error: null,
  };
  private motions: ReadonlyMap<MotionId, VRMAnimation> | null = null;
  private bundle: PlaybackBundle | null = null;
  private avatarGeneration = 0;
  private avatarRequest: AvatarRequest | null = null;
  private fade: ActiveFade | null = null;
  private pendingRequest: MotionRequest | null = null;
  private playbackGeneration = 0;
  private persistentMotion: PersistentMotionId = PERSISTENT_MOTION_ID;
  private oneShot: ActiveOneShot | null = null;
  private queuedReturn: QueuedReturn | null = null;
  private committingAvatarReplacement = false;
  private committingTransition = false;
  private disposed = false;

  public constructor(private readonly options: AnimationControllerOptions) {}

  public get snapshot(): ControllerSnapshot {
    return { ...this.state };
  }

  public async initialize(id: AvatarId): Promise<AvatarSwitchResult> {
    if (this.disposed) {
      throw new Error("AnimationController is disposed");
    }
    this.updateState({
      requestedAvatar: id,
      loading: true,
      error: null,
    });

    try {
      this.motions = await this.options.assets.loadMotions();
      return await this.switchAvatar(id);
    } catch (error) {
      this.updateState({
        requestedAvatar: null,
        loading: false,
        error: error instanceof Error ? error.message : "Unable to initialize",
      });
      throw error;
    }
  }

  public switchAvatar(id: AvatarId): Promise<AvatarSwitchResult> {
    if (this.disposed) {
      return Promise.resolve("superseded");
    }
    if (this.motions === null) {
      return Promise.reject(
        new Error("AnimationController must be initialized first"),
      );
    }

    if (this.state.avatar === id && this.bundle !== null) {
      this.avatarGeneration += 1;
      this.avatarRequest = null;
      this.updateState({
        requestedAvatar: null,
        loading: false,
        error: null,
      });
      return Promise.resolve("applied");
    }

    if (this.avatarRequest?.id === id) {
      return this.avatarRequest.promise;
    }

    const generation = ++this.avatarGeneration;
    this.updateState({
      requestedAvatar: id,
      loading: true,
      error: null,
    });

    const promise = this.performAvatarSwitch(id, generation).finally(() => {
      if (this.avatarRequest?.promise === promise) {
        this.avatarRequest = null;
      }
    });
    this.avatarRequest = { id, promise };
    return promise;
  }

  public requestMotion(
    id: MotionId,
    lifecycle?: OneShotLifecycle,
  ): boolean {
    if (
      this.disposed ||
      this.committingAvatarReplacement ||
      this.committingTransition ||
      this.bundle === null ||
      this.state.motion === null
    ) {
      return false;
    }

    const avatar = this.state.avatar;
    if (avatar === null || !isMotionCompatibleWithAvatar(id, avatar)) {
      return false;
    }

    const role = motionDefinition(id).role;
    if (
      (role === "persistent" && lifecycle !== undefined) ||
      (role === "oneShot" && lifecycle === undefined)
    ) {
      return false;
    }
    if (role === "persistent") {
      this.persistentMotion = id as PersistentMotionId;
    }

    if (this.fade !== null) {
      if (
        role === "oneShot" &&
        (id === this.fade.targetId || id === this.pendingRequest?.id)
      ) {
        return false;
      }
      if (id === this.fade.targetId) {
        if (this.pendingRequest === null) {
          return false;
        }
        this.cancelPendingLifecycle();
        return true;
      }
      const replaced = this.pendingRequest?.ownership;
      this.pendingRequest = {
        id,
        ownership: lifecycle === undefined
          ? undefined
          : this.createOwnership(lifecycle),
      };
      this.cancelOwnership(replaced);
      return true;
    }

    if (id === this.state.motion) {
      return false;
    }

    this.playbackGeneration += 1;
    this.startTransition({
      id,
      ownership: lifecycle === undefined
        ? undefined
        : this.createOwnership(lifecycle),
    });
    return true;
  }

  public cancelOneShot(): void {
    if (this.disposed) {
      return;
    }

    this.playbackGeneration += 1;
    this.cancelOutstandingOneShots();
    this.transitionToPersistentAfterCancellation();
  }

  public update(delta: number): void {
    if (this.bundle === null) {
      return;
    }

    this.bundle.mixer.update(delta);
    this.options.applyBehavior?.(this.bundle.vrm, delta);
    this.bundle.vrm.update(delta);

    if (this.fade !== null) {
      this.fade.remaining -= delta;
      if (this.fade.remaining <= 0) {
        this.fade.source.stop();
        this.fade = null;
        const pending = this.pendingRequest;
        this.pendingRequest = null;
        if (pending !== null && pending.id !== this.state.motion) {
          this.playbackGeneration += 1;
          this.startTransition(pending);
        }
      }
    }

    const queuedReturn = this.queuedReturn;
    this.queuedReturn = null;
    if (
      queuedReturn !== null &&
      queuedReturn.generation === this.playbackGeneration &&
      this.oneShot?.generation === queuedReturn.generation
    ) {
      this.oneShot = null;
      this.requestMotion(queuedReturn.motion);
      this.completeOwnership(queuedReturn.ownership);
    }
  }

  public resetSpringBones(): void {
    this.bundle?.vrm.springBoneManager?.reset();
  }

  public dispose(): void {
    if (this.disposed) {
      return;
    }

    this.disposed = true;
    this.avatarGeneration += 1;
    this.avatarRequest = null;
    this.playbackGeneration += 1;
    this.cancelOutstandingOneShots();
    this.fade = null;

    const bundle = this.bundle;
    this.bundle = null;
    if (bundle !== null) {
      this.disposeBundle(bundle);
    }

    this.updateState({
      avatar: null,
      requestedAvatar: null,
      motion: null,
      loading: false,
      error: null,
    });
  }

  private async performAvatarSwitch(
    id: AvatarId,
    generation: number,
  ): Promise<AvatarSwitchResult> {
    let vrm: VRM | null = null;
    try {
      vrm = await this.options.assets.loadAvatar(id);
      if (generation !== this.avatarGeneration) {
        this.options.adapters.disposeVrm(vrm);
        return "superseded";
      }

      const replacement = this.buildBundle(vrm, id);
      vrm = null;
      try {
        this.options.preflightAvatar?.(replacement.vrm);
      } catch (error) {
        this.disposeBundle(replacement);
        throw error;
      }
      const previous = this.bundle;

      this.options.scene.add(replacement.vrm.scene);
      this.bundle = replacement;
      this.playbackGeneration += 1;
      this.committingAvatarReplacement = true;
      try {
        this.cancelOutstandingOneShots();
      } finally {
        this.committingAvatarReplacement = false;
      }
      this.fade = null;
      this.persistentMotion = PERSISTENT_MOTION_ID;
      this.startPersistentPose(replacement);
      if (previous !== null) {
        this.disposeBundle(previous);
      }

      this.updateState({
        avatar: id,
        requestedAvatar: null,
        motion: PERSISTENT_MOTION_ID,
        loading: false,
        error: null,
      });
      return "applied";
    } catch (error) {
      if (vrm !== null) {
        this.options.adapters.disposeVrm(vrm);
      }
      if (generation !== this.avatarGeneration) {
        return "superseded";
      }
      this.updateState({
        requestedAvatar: null,
        loading: false,
        error: error instanceof Error ? error.message : "Unable to load avatar",
      });
      throw error;
    }
  }

  private buildBundle(vrm: VRM, avatar: AvatarId): PlaybackBundle {
    if (this.motions === null) {
      throw new Error("Cached motions are unavailable");
    }

    this.options.adapters.prepareVrm(vrm);
    const mixer = this.options.adapters.createMixer(vrm.scene);
    const clips = new Map<MotionId, AnimationClip>();
    const actions = new Map<MotionId, AnimationAction>();

    try {
      for (const { id } of motionDefinitionsForAvatar(avatar)) {
        const animation = this.motions.get(id);
        if (animation === undefined) {
          throw new Error(`Missing cached motion: ${id}`);
        }

        const clip = this.options.adapters.createClip(id, animation, vrm);
        if (
          !Number.isFinite(clip.duration) ||
          clip.duration <= 0 ||
          clip.tracks.length === 0
        ) {
          throw new Error(`Motion ${id} produced an empty animation clip`);
        }

        clip.name = id;
        clips.set(id, clip);
        actions.set(id, mixer.clipAction(clip));
      }
    } catch (error) {
      mixer.stopAllAction();
      for (const clip of clips.values()) {
        mixer.uncacheClip(clip);
      }
      mixer.uncacheRoot(vrm.scene);
      throw error;
    }
    const finishedListener = (event: { action: AnimationAction }): void => {
      const oneShot = this.oneShot;
      if (
        this.bundle?.mixer === mixer &&
        oneShot !== null &&
        event.action === oneShot.action &&
        oneShot.generation === this.playbackGeneration
      ) {
        this.queuedReturn = {
          generation: oneShot.generation,
          motion: oneShot.returnTo,
          ownership: oneShot.ownership,
        };
      }
    };
    mixer.addEventListener("finished", finishedListener);
    return { vrm, mixer, clips, actions, finishedListener };
  }

  private startPersistentPose(bundle: PlaybackBundle): void {
    const pose = bundle.actions.get(PERSISTENT_MOTION_ID);
    if (pose === undefined) {
      throw new Error(`Missing action: ${PERSISTENT_MOTION_ID}`);
    }

    pose
      .reset()
      .setLoop(LoopRepeat, Number.POSITIVE_INFINITY)
      .setEffectiveTimeScale(1)
      .setEffectiveWeight(1);
    pose.clampWhenFinished = false;
    pose.play();
  }

  private startTransition(request: MotionRequest): void {
    if (this.bundle === null || this.state.motion === null) {
      return;
    }

    const { id, ownership } = request;

    const source = this.bundle.actions.get(this.state.motion);
    const target = this.bundle.actions.get(id);
    if (source === undefined || target === undefined) {
      throw new Error(`Missing action for transition to ${id}`);
    }

    const role = motionDefinition(id).role;
    let startedOwnership: OneShotOwnership | undefined;
    this.committingTransition = true;
    try {
      target
        .reset()
        .setLoop(
          role === "persistent" ? LoopRepeat : LoopOnce,
          role === "persistent" ? Number.POSITIVE_INFINITY : 1,
        )
        .setEffectiveTimeScale(1)
        .setEffectiveWeight(1);
      target.clampWhenFinished = role === "oneShot";
      this.cancelActiveLifecycle();
      target.play();
      source.crossFadeTo(target, FADE_DURATION, false);

      if (role === "persistent") {
        this.persistentMotion = id as PersistentMotionId;
      } else {
        if (ownership === undefined) {
          throw new Error(`Missing lifecycle for one-shot motion: ${id}`);
        }
        this.oneShot = {
          action: target,
          generation: this.playbackGeneration,
          returnTo: this.persistentMotion,
          ownership,
          started: false,
        };
      }
      this.fade = {
        source,
        target,
        targetId: id,
        remaining: FADE_DURATION,
      };
      this.updateState({ motion: id });
      if (this.oneShot?.action === target && !this.oneShot.started) {
        this.oneShot.started = true;
        startedOwnership = this.oneShot.ownership;
      }
    } finally {
      this.committingTransition = false;
    }
    startedOwnership?.lifecycle.started();
    this.options.onTransitionStarted?.(id);
  }

  private cancelPendingLifecycle(): void {
    const ownership = this.pendingRequest?.ownership;
    this.pendingRequest = null;
    this.cancelOwnership(ownership);
  }

  private cancelActiveLifecycle(): void {
    const ownership = this.oneShot?.ownership;
    this.oneShot = null;
    this.queuedReturn = null;
    this.cancelOwnership(ownership);
  }

  private cancelOutstandingOneShots(): void {
    const ownerships = new Set<OneShotOwnership>();
    if (this.pendingRequest?.ownership !== undefined) {
      ownerships.add(this.pendingRequest.ownership);
    }
    if (this.queuedReturn !== null) {
      ownerships.add(this.queuedReturn.ownership);
    }
    if (this.oneShot !== null) {
      ownerships.add(this.oneShot.ownership);
    }
    this.pendingRequest = null;
    this.queuedReturn = null;
    this.oneShot = null;
    for (const ownership of ownerships) {
      this.cancelOwnership(ownership);
    }
  }

  private createOwnership(lifecycle: OneShotLifecycle): OneShotOwnership {
    return { lifecycle, terminal: false };
  }

  private cancelOwnership(ownership: OneShotOwnership | undefined): void {
    if (ownership === undefined || ownership.terminal) {
      return;
    }
    ownership.terminal = true;
    ownership.lifecycle.cancelled();
  }

  private completeOwnership(ownership: OneShotOwnership): void {
    if (ownership.terminal) {
      return;
    }
    ownership.terminal = true;
    ownership.lifecycle.completed();
  }

  private transitionToPersistentAfterCancellation(): void {
    if (this.bundle === null || this.state.motion === null) {
      return;
    }

    if (this.fade !== null) {
      this.fade.source.stop();
      if (this.fade.targetId === this.persistentMotion) {
        this.fade.target.setEffectiveWeight(1);
        this.fade = null;
        return;
      }
      this.fade = null;
    }
    if (this.state.motion !== this.persistentMotion) {
      this.startTransition({ id: this.persistentMotion });
    }
  }

  private disposeBundle(bundle: PlaybackBundle): void {
    bundle.mixer.removeEventListener("finished", bundle.finishedListener);
    bundle.mixer.stopAllAction();
    for (const clip of bundle.clips.values()) {
      bundle.mixer.uncacheClip(clip);
    }
    bundle.mixer.uncacheRoot(bundle.vrm.scene);
    this.options.scene.remove(bundle.vrm.scene);
    this.options.adapters.disposeVrm(bundle.vrm);
  }

  private updateState(changes: Partial<ControllerSnapshot>): void {
    this.state = { ...this.state, ...changes };
    this.options.onStateChange?.(this.snapshot);
  }
}
