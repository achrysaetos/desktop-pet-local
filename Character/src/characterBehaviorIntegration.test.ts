import {
  AnimationClip,
  AnimationMixer,
  Group,
  NumberKeyframeTrack,
  Scene,
} from "three";
import type { VRM } from "@pixiv/three-vrm";
import { VRMAnimation } from "@pixiv/three-vrm-animation";
import { describe, expect, it, vi } from "vitest";

import {
  AnimationController,
  type OneShotLifecycle,
  type PlaybackAdapters,
} from "./animationController";
import { BehaviorDirector } from "./behaviorDirector";
import { MOTIONS, type MotionId } from "./catalog";
import type { CharacterEvent, CharacterSnapshot } from "./protocol";
import {
  VrmBehaviorApplicator,
  type BehaviorMotionPort,
} from "./vrmBehaviorApplicator";

describe("character behavior integration", () => {
  it("returns completed reactions to idle and ignores stale ambient completion after preemption", async () => {
    const vrm = {
      scene: new Group(),
      update: vi.fn(),
    } as unknown as VRM;
    const mixer = new AnimationMixer(vrm.scene);
    const clips = new Map<MotionId, AnimationClip>();
    const adapters: PlaybackAdapters = {
      prepareVrm: vi.fn(),
      createMixer: () => mixer,
      createClip: (id) => {
        const clip = syntheticClip(id, id === "acknowledging" ? 0.5 : 10);
        clips.set(id, clip);
        return clip;
      },
      disposeVrm: vi.fn(),
    };
    const transitionStarts: MotionId[] = [];
    const controller = new AnimationController({
      scene: new Scene(),
      assets: {
        loadAvatar: vi.fn(async () => vrm),
        loadMotions: vi.fn(async () => new Map(
          MOTIONS.map(({ id }) => [id, new VRMAnimation()] as const),
        )),
      },
      adapters,
      onTransitionStarted: (id) => transitionStarts.push(id),
    });
    await controller.initialize("female");

    const lifecycles = new Map<MotionId, OneShotLifecycle>();
    const motionPort: BehaviorMotionPort = {
      cancelReaction: () => controller.cancelOneShot(),
      playReaction: (id, lifecycle) => {
        const observed = {
          started: vi.fn(() => lifecycle.started()),
          completed: vi.fn(() => lifecycle.completed()),
          cancelled: vi.fn(() => lifecycle.cancelled()),
        };
        lifecycles.set(id, observed);
        return controller.requestMotion(id, observed);
      },
    };
    const clock = {
      now: 0,
      nowMilliseconds: () => clock.now,
    };
    const director = new BehaviorDirector(
      new VrmBehaviorApplicator(motionPort),
      { clock, random: () => 0 },
    );

    director.setSnapshot(snapshot(1n, { contextEpoch: 2n, mode: "ready" }));
    director.dispatchEvent(event(1n, 2n, "turnCompleted"));
    controller.update(0.25);
    const acknowledging = mixer.existingAction(clips.get("acknowledging")!)!;
    mixer.dispatchEvent({ type: "finished", action: acknowledging, direction: 1 });
    controller.update(0);
    controller.update(0.25);

    expect(transitionStarts).toEqual(["acknowledging", "standing_idle"]);
    expect(controller.snapshot.motion).toBe("standing_idle");
    expect(director.hasActiveReaction).toBe(false);
    expect(lifecycles.get("acknowledging")?.completed).toHaveBeenCalledOnce();

    director.tick(0, EMPTY_AMBIENT_FRAME);
    clock.now = 240_000;
    director.tick(0, EMPTY_AMBIENT_FRAME);
    const ambientLifecycle = lifecycles.get("weight_shift")!;
    const weightShift = mixer.existingAction(clips.get("weight_shift")!)!;
    expect(transitionStarts.at(-1)).toBe("weight_shift");
    expect(ambientLifecycle.started).toHaveBeenCalledOnce();

    director.dispatchEvent(event(2n, 2n, "turnFailed"));
    expect(ambientLifecycle.cancelled).toHaveBeenCalledOnce();
    controller.update(0.25);

    expect(
      transitionStarts.filter((motion) => motion === "head_shake"),
    ).toHaveLength(1);
    expect(controller.snapshot.motion).toBe("head_shake");
    expect(director.hasActiveReaction).toBe(true);

    mixer.dispatchEvent({ type: "finished", action: weightShift, direction: 1 });
    controller.update(0);

    expect(ambientLifecycle.completed).not.toHaveBeenCalled();
    expect(controller.snapshot.motion).toBe("head_shake");
    expect(director.hasActiveReaction).toBe(true);

    ambientLifecycle.completed();

    expect(ambientLifecycle.completed).toHaveBeenCalledOnce();
    expect(controller.snapshot.motion).toBe("head_shake");
    expect(director.hasActiveReaction).toBe(true);
  });
});

const EMPTY_AMBIENT_FRAME = {
  blinkWeight: 0,
  unattendedGaze: null,
  vowelWeight: 0,
};

function syntheticClip(id: MotionId, duration: number): AnimationClip {
  return new AnimationClip(id, duration, [
    new NumberKeyframeTrack(".position[x]", [0, duration], [0, 1]),
  ]);
}

function snapshot(
  revision: bigint,
  overrides: Partial<CharacterSnapshot> = {},
): CharacterSnapshot {
  return {
    protocolVersion: 3,
    revision,
    contextEpoch: 1n,
    mode: "ready",
    isStreaming: false,
    hasActiveTool: false,
    reducedMotion: false,
    renderPolicy: "active",
    avatar: "female",
    scale: "medium",
    dancing: false,
    ...overrides,
  };
}

function event(
  sequence: bigint,
  contextEpoch: bigint,
  kind: "turnCompleted" | "turnFailed",
): CharacterEvent {
  return {
    protocolVersion: 3,
    sequence,
    contextEpoch,
    kind,
  };
}
