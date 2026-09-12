import {
  AnimationClip,
  AnimationMixer,
  Group,
  NumberKeyframeTrack,
  type Object3D,
  Scene,
} from "three";
import type { VRM } from "@pixiv/three-vrm";
import { VRMAnimation } from "@pixiv/three-vrm-animation";
import { describe, expect, it, vi } from "vitest";

import {
  AnimationController,
  type AnimationAssets,
  type OneShotLifecycle,
  type PlaybackAdapters,
} from "./animationController";
import {
  MOTIONS,
  motionDefinitionsForAvatar,
  type AvatarId,
  type MotionId,
} from "./catalog";

function fakeVrm(name: string): VRM {
  const scene = new Group();
  scene.name = name;
  return { scene, update: vi.fn() } as unknown as VRM;
}

function motionMap(): ReadonlyMap<MotionId, VRMAnimation> {
  return new Map(
    MOTIONS.map(({ id }) => [id, new VRMAnimation()] as const),
  );
}

function syntheticClip(id: MotionId, duration = 10): AnimationClip {
  return new AnimationClip(id, duration, [
    new NumberKeyframeTrack(".position[x]", [0, duration], [0, 1]),
  ]);
}

function deferred<T>() {
  let resolve!: (value: T) => void;
  let reject!: (reason?: unknown) => void;
  const promise = new Promise<T>((resolvePromise, rejectPromise) => {
    resolve = resolvePromise;
    reject = rejectPromise;
  });
  return { promise, reject, resolve };
}

function lifecycleSpy(): OneShotLifecycle {
  return { started: vi.fn(), completed: vi.fn(), cancelled: vi.fn() };
}

function createHarness(options: {
  preflightAvatar?: (vrm: VRM) => void;
  onMixerCreated?: (mixer: AnimationMixer, root: Object3D) => void;
} = {}) {
  const avatars = {
    female: fakeVrm("female"),
    male: fakeVrm("male"),
  } satisfies Record<AvatarId, VRM>;
  const motions = motionMap();
  const loadMotions = vi.fn(async () => motions);
  const loadAvatar = vi.fn(async (id: AvatarId) => avatars[id]);
  const assets: AnimationAssets = { loadMotions, loadAvatar };
  const mixers: AnimationMixer[] = [];
  const clips = new Map<MotionId, AnimationClip>();
  const durations = new Map<MotionId, number>();
  const createdClips: Array<{
    id: MotionId;
    clip: AnimationClip;
    vrm: VRM;
  }> = [];
  const disposed: VRM[] = [];
  const adapters: PlaybackAdapters = {
    prepareVrm(vrm) {
      vrm.scene.traverse((object) => {
        object.frustumCulled = false;
      });
    },
    createMixer(root) {
      const mixer = new AnimationMixer(root);
      mixers.push(mixer);
      options.onMixerCreated?.(mixer, root);
      return mixer;
    },
    createClip: vi.fn((id, _animation, vrm) => {
      const clip = syntheticClip(id, durations.get(id) ?? 10);
      clips.set(id, clip);
      createdClips.push({ id, clip, vrm });
      return clip;
    }),
    disposeVrm(vrm) {
      disposed.push(vrm);
    },
  };
  const scene = new Scene();
  const snapshots: unknown[] = [];
  const committed: VRM[] = [];
  const transitionStarts: MotionId[] = [];
  const controller = new AnimationController({
    scene,
    assets,
    adapters,
    onStateChange: (snapshot) => snapshots.push(snapshot),
    preflightAvatar: options.preflightAvatar ?? ((vrm) => committed.push(vrm)),
    onTransitionStarted: (id) => transitionStarts.push(id),
  });

  return {
    adapters,
    assets,
    avatars,
    clips,
    committed,
    controller,
    createdClips,
    disposed,
    durations,
    loadAvatar,
    loadMotions,
    mixers,
    motions,
    scene,
    snapshots,
    transitionStarts,
  };
}

describe("AnimationController", () => {
  it("reports actual one-shot start and completion exactly once", async () => {
    const harness = createHarness();
    harness.durations.set("acknowledging", 0.5);
    await harness.controller.initialize("female");
    const lifecycle = lifecycleSpy();

    expect(
      harness.controller.requestMotion("acknowledging", lifecycle),
    ).toBe(true);
    expect(lifecycle.started).toHaveBeenCalledOnce();
    const action = harness.mixers[0]!.existingAction(
      harness.clips.get("acknowledging")!,
    )!;
    harness.mixers[0]!.dispatchEvent({
      type: "finished",
      action,
      direction: 1,
    });
    harness.mixers[0]!.dispatchEvent({
      type: "finished",
      action,
      direction: 1,
    });
    harness.controller.update(0);
    harness.controller.update(0);

    expect(lifecycle.completed).toHaveBeenCalledOnce();
    expect(lifecycle.cancelled).not.toHaveBeenCalled();
  });

  it("cancels active and not-yet-started one-shots without completing them", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const first = lifecycleSpy();
    const pending = lifecycleSpy();

    expect(harness.controller.requestMotion("acknowledging", first)).toBe(true);
    expect(harness.controller.requestMotion("head_shake", pending)).toBe(true);
    harness.controller.cancelOneShot();

    expect(first.started).toHaveBeenCalledOnce();
    expect(first.cancelled).toHaveBeenCalledOnce();
    expect(pending.cancelled).toHaveBeenCalledOnce();
    expect(first.completed).not.toHaveBeenCalled();
    expect(pending.started).not.toHaveBeenCalled();
    expect(harness.controller.snapshot.motion).toBe("standing_idle");
  });

  it("reports one terminal callback for each accepted request sharing a lifecycle", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const shared = lifecycleSpy();

    expect(harness.controller.requestMotion("acknowledging", shared)).toBe(true);
    expect(harness.controller.requestMotion("head_shake", shared)).toBe(true);
    harness.controller.cancelOneShot();

    expect(shared.started).toHaveBeenCalledOnce();
    expect(shared.cancelled).toHaveBeenCalledTimes(2);
    expect(shared.completed).not.toHaveBeenCalled();
  });

  it("returns a cancelled fading one-shot to idle with the shared crossfade", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const mixer = harness.mixers[0]!;
    const idle = mixer.existingAction(harness.clips.get("standing_idle")!)!;
    const action = mixer.existingAction(harness.clips.get("acknowledging")!)!;

    harness.controller.requestMotion("acknowledging", lifecycleSpy());
    harness.controller.update(0.125);
    harness.controller.cancelOneShot();
    harness.controller.update(0.125);

    expect(harness.controller.snapshot.motion).toBe("standing_idle");
    expect(action.isRunning()).toBe(true);
    expect(action.getEffectiveWeight()).toBeCloseTo(0.5, 5);
    expect(idle.getEffectiveWeight()).toBeCloseTo(0.5, 5);

    harness.controller.update(0.125);
    expect(action.isRunning()).toBe(false);
    expect(idle.isRunning()).toBe(true);
  });

  it("rejects invalid lifecycle roles and requests outside active playback", async () => {
    const harness = createHarness();
    const lifecycle = lifecycleSpy();

    expect(
      harness.controller.requestMotion("acknowledging", lifecycle),
    ).toBe(false);
    await harness.controller.initialize("female");
    expect(harness.controller.requestMotion("acknowledging")).toBe(false);
    expect(
      harness.controller.requestMotion("standing_idle", lifecycle),
    ).toBe(false);
    harness.controller.dispose();
    expect(
      harness.controller.requestMotion("acknowledging", lifecycle),
    ).toBe(false);
  });

  it("does not replace lifecycle ownership for active or pending duplicates", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const active = lifecycleSpy();
    const activeDuplicate = lifecycleSpy();
    const pending = lifecycleSpy();
    const pendingDuplicate = lifecycleSpy();

    expect(harness.controller.requestMotion("acknowledging", active)).toBe(true);
    expect(
      harness.controller.requestMotion("acknowledging", activeDuplicate),
    ).toBe(false);
    expect(harness.controller.requestMotion("head_shake", pending)).toBe(true);
    expect(
      harness.controller.requestMotion("head_shake", pendingDuplicate),
    ).toBe(false);
    harness.controller.cancelOneShot();

    expect(active.cancelled).toHaveBeenCalledOnce();
    expect(pending.cancelled).toHaveBeenCalledOnce();
    expect(activeDuplicate.started).not.toHaveBeenCalled();
    expect(activeDuplicate.cancelled).not.toHaveBeenCalled();
    expect(pendingDuplicate.started).not.toHaveBeenCalled();
    expect(pendingDuplicate.cancelled).not.toHaveBeenCalled();
  });

  it("cancels a replaced pending lifecycle before the replacement starts", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const active = lifecycleSpy();
    const replaced = lifecycleSpy();
    const replacement = lifecycleSpy();

    harness.controller.requestMotion("acknowledging", active);
    harness.controller.requestMotion("head_shake", replaced);
    harness.controller.requestMotion("female_dance_i", replacement);

    expect(replaced.cancelled).toHaveBeenCalledOnce();
    expect(replaced.started).not.toHaveBeenCalled();
    expect(replacement.started).not.toHaveBeenCalled();

    harness.controller.update(0.25);
    expect(active.cancelled).toHaveBeenCalledOnce();
    expect(replacement.started).toHaveBeenCalledOnce();
  });

  it("does not orphan a reentrant request while replacing an active one-shot", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const third = lifecycleSpy();
    let thirdAccepted: boolean | null = null;
    const outgoing: OneShotLifecycle = {
      started: vi.fn(),
      completed: vi.fn(),
      cancelled: vi.fn(() => {
        thirdAccepted = harness.controller.requestMotion("female_dance_i", third);
      }),
    };
    const incoming = lifecycleSpy();

    const outgoingAccepted = harness.controller.requestMotion(
      "acknowledging",
      outgoing,
    );
    harness.controller.update(0.25);
    const incomingAccepted = harness.controller.requestMotion(
      "head_shake",
      incoming,
    );
    harness.controller.cancelOneShot();

    expect(outgoingAccepted).toBe(true);
    expect(incomingAccepted).toBe(true);
    expect(thirdAccepted).toBe(false);
    expect(outgoing.cancelled).toHaveBeenCalledOnce();
    expect(outgoing.completed).not.toHaveBeenCalled();
    expect(incoming.cancelled).toHaveBeenCalledOnce();
    expect(incoming.completed).not.toHaveBeenCalled();
    expect(third.started).not.toHaveBeenCalled();
    expect(third.completed).not.toHaveBeenCalled();
    expect(third.cancelled).not.toHaveBeenCalled();
  });

  it("cancels a queued completion without later reporting completion", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const lifecycle = lifecycleSpy();
    const mixer = harness.mixers[0]!;

    harness.controller.requestMotion("acknowledging", lifecycle);
    const action = mixer.existingAction(harness.clips.get("acknowledging")!)!;
    mixer.dispatchEvent({ type: "finished", action, direction: 1 });
    harness.controller.cancelOneShot();
    harness.controller.update(0);

    expect(lifecycle.cancelled).toHaveBeenCalledOnce();
    expect(lifecycle.completed).not.toHaveBeenCalled();
  });

  it("cancels lifecycle ownership exactly once when replacing the avatar", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const active = lifecycleSpy();
    const pending = lifecycleSpy();
    const oldMixer = harness.mixers[0]!;

    harness.controller.requestMotion("acknowledging", active);
    const oldAction = oldMixer.existingAction(
      harness.clips.get("acknowledging")!,
    )!;
    harness.controller.requestMotion("head_shake", pending);
    await harness.controller.switchAvatar("male");
    oldMixer.dispatchEvent({
      type: "finished",
      action: oldAction,
      direction: 1,
    });
    harness.controller.update(0);

    expect(active.cancelled).toHaveBeenCalledOnce();
    expect(pending.cancelled).toHaveBeenCalledOnce();
    expect(active.completed).not.toHaveBeenCalled();
    expect(pending.started).not.toHaveBeenCalled();
    expect(harness.controller.snapshot.motion).toBe("standing_idle");
  });

  it("rejects reentrant motion requests while committing avatar replacement", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const reentrant = lifecycleSpy();
    let accepted: boolean | null = null;
    const active: OneShotLifecycle = {
      started: vi.fn(),
      completed: vi.fn(),
      cancelled: vi.fn(() => {
        accepted = harness.controller.requestMotion("head_shake", reentrant);
      }),
    };

    harness.controller.requestMotion("acknowledging", active);
    await harness.controller.switchAvatar("male");

    expect(accepted).toBe(false);
    expect(active.cancelled).toHaveBeenCalledOnce();
    expect(reentrant.started).not.toHaveBeenCalled();
    expect(reentrant.completed).not.toHaveBeenCalled();
    expect(reentrant.cancelled).not.toHaveBeenCalled();
    expect(harness.controller.snapshot.motion).toBe("standing_idle");
  });

  it("cancels lifecycle ownership exactly once when disposed", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const active = lifecycleSpy();
    const pending = lifecycleSpy();
    const mixer = harness.mixers[0]!;

    harness.controller.requestMotion("acknowledging", active);
    const action = mixer.existingAction(harness.clips.get("acknowledging")!)!;
    harness.controller.requestMotion("head_shake", pending);
    harness.controller.dispose();
    harness.controller.dispose();
    mixer.dispatchEvent({ type: "finished", action, direction: 1 });

    expect(active.cancelled).toHaveBeenCalledOnce();
    expect(pending.cancelled).toHaveBeenCalledOnce();
    expect(active.completed).not.toHaveBeenCalled();
    expect(pending.started).not.toHaveBeenCalled();
  });

  it("initializes every action and starts the persistent pose", async () => {
    const harness = createHarness();

    await expect(harness.controller.initialize("female")).resolves.toBe(
      "applied",
    );

    expect(harness.assets.loadMotions).toHaveBeenCalledOnce();
    expect(harness.assets.loadAvatar).toHaveBeenCalledWith("female");
    expect(harness.clips.size).toBe(
      motionDefinitionsForAvatar("female").length,
    );
    expect(harness.scene.children).toEqual([harness.avatars.female.scene]);
    expect(harness.committed).toEqual([harness.avatars.female]);
    expect(harness.controller.snapshot).toEqual({
      avatar: "female",
      requestedAvatar: null,
      motion: "standing_idle",
      loading: false,
      error: null,
    });

    const mixer = harness.mixers[0];
    const poseClip = harness.clips.get("standing_idle");
    expect(mixer).toBeDefined();
    expect(poseClip).toBeDefined();
    expect(mixer?.existingAction(poseClip!)).toMatchObject({
      clampWhenFinished: false,
    });
    expect(mixer?.existingAction(poseClip!)?.isRunning()).toBe(true);
  });

  it("builds and accepts only dances compatible with the active avatar", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");

    const femaleClipIds = harness.createdClips
      .filter(({ vrm }) => vrm === harness.avatars.female)
      .map(({ id }) => id);
    expect(femaleClipIds).toContain("female_dance_i");
    expect(femaleClipIds).not.toContain("male_dance_i");

    const rejectedMaleDance = lifecycleSpy();
    expect(
      harness.controller.requestMotion("male_dance_i", rejectedMaleDance),
    ).toBe(false);
    expect(rejectedMaleDance.started).not.toHaveBeenCalled();
    expect(rejectedMaleDance.cancelled).not.toHaveBeenCalled();

    await harness.controller.switchAvatar("male");
    const maleClipIds = harness.createdClips
      .filter(({ vrm }) => vrm === harness.avatars.male)
      .map(({ id }) => id);
    expect(maleClipIds).toContain("male_dance_i");
    expect(maleClipIds).not.toContain("female_dance_i");
  });

  it("rebuilds clips for an accepted avatar without reloading motions", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");

    await expect(harness.controller.switchAvatar("male")).resolves.toBe(
      "applied",
    );

    expect(harness.assets.loadMotions).toHaveBeenCalledOnce();
    expect(harness.assets.loadAvatar).toHaveBeenNthCalledWith(2, "male");
    const femaleMotionCount = motionDefinitionsForAvatar("female").length;
    const maleMotionCount = motionDefinitionsForAvatar("male").length;
    expect(harness.createdClips).toHaveLength(
      femaleMotionCount + maleMotionCount,
    );
    expect(harness.createdClips.slice(femaleMotionCount).map(({ vrm }) => vrm)).toEqual(
      Array(maleMotionCount).fill(harness.avatars.male),
    );
    expect(harness.disposed).toEqual([harness.avatars.female]);
    expect(harness.scene.children).toEqual([harness.avatars.male.scene]);
    expect(harness.controller.snapshot).toMatchObject({
      avatar: "male",
      requestedAvatar: null,
      motion: "standing_idle",
      loading: false,
      error: null,
    });
  });

  it("coalesces duplicate loads and disposes a completion superseded by the current avatar", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const pendingMale = deferred<VRM>();
    harness.loadAvatar.mockImplementation(async (id) =>
      id === "male" ? pendingMale.promise : harness.avatars[id],
    );

    const first = harness.controller.switchAvatar("male");
    const duplicate = harness.controller.switchAvatar("male");

    expect(duplicate).toBe(first);
    await expect(harness.controller.switchAvatar("female")).resolves.toBe(
      "applied",
    );
    pendingMale.resolve(harness.avatars.male);
    await expect(first).resolves.toBe("superseded");

    expect(harness.loadAvatar).toHaveBeenCalledTimes(2);
    expect(harness.createdClips).toHaveLength(
      motionDefinitionsForAvatar("female").length,
    );
    expect(harness.disposed).toEqual([harness.avatars.male]);
    expect(harness.scene.children).toEqual([harness.avatars.female.scene]);
    expect(harness.controller.snapshot).toMatchObject({
      avatar: "female",
      requestedAvatar: null,
      loading: false,
      error: null,
    });
  });

  it("retains the current avatar when the latest replacement fails", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    harness.loadAvatar.mockRejectedValueOnce(new Error("male unavailable"));

    await expect(harness.controller.switchAvatar("male")).rejects.toThrow(
      "male unavailable",
    );

    expect(harness.scene.children).toEqual([harness.avatars.female.scene]);
    expect(harness.disposed).toEqual([]);
    expect(harness.controller.snapshot).toMatchObject({
      avatar: "female",
      requestedAvatar: null,
      motion: "standing_idle",
      loading: false,
      error: "male unavailable",
    });
  });

  it("keeps the previous bundle when replacement preflight fails", async () => {
    let candidateMixer: AnimationMixer | null = null;
    const harness = createHarness({
      preflightAvatar: (vrm) => {
        if (vrm.scene.name === "male") {
          throw new Error("male framing failed");
        }
      },
      onMixerCreated: (mixer, root) => {
        if (root.name === "male") {
          candidateMixer = mixer;
          vi.spyOn(mixer, "stopAllAction");
          vi.spyOn(mixer, "uncacheRoot");
        }
      },
    });
    await harness.controller.initialize("female");
    const previousMixer = harness.mixers[0]!;
    const previousStop = vi.spyOn(previousMixer, "stopAllAction");
    const previousUncache = vi.spyOn(previousMixer, "uncacheRoot");

    await expect(harness.controller.switchAvatar("male")).rejects.toThrow(
      "male framing failed",
    );

    expect(harness.scene.children).toEqual([harness.avatars.female.scene]);
    expect(previousStop).not.toHaveBeenCalled();
    expect(previousUncache).not.toHaveBeenCalled();
    expect(harness.disposed).toEqual([harness.avatars.male]);
    expect(candidateMixer).not.toBeNull();
    expect(vi.mocked(candidateMixer!.stopAllAction)).toHaveBeenCalledOnce();
    expect(vi.mocked(candidateMixer!.uncacheRoot)).toHaveBeenCalledOnce();
    expect(harness.controller.snapshot).toMatchObject({
      avatar: "female",
      motion: "standing_idle",
      requestedAvatar: null,
      loading: false,
      error: "male framing failed",
    });
  });

  it("ignores a failure from a superseded avatar request", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const pendingMale = deferred<VRM>();
    harness.loadAvatar.mockImplementation(async (id) =>
      id === "male" ? pendingMale.promise : harness.avatars[id],
    );

    const stale = harness.controller.switchAvatar("male");
    await harness.controller.switchAvatar("female");
    pendingMale.reject(new Error("late failure"));

    await expect(stale).resolves.toBe("superseded");
    expect(harness.controller.snapshot).toMatchObject({
      avatar: "female",
      requestedAvatar: null,
      loading: false,
      error: null,
    });
  });

  it("crossfades to a one-shot and stops the source after the fade", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const mixer = harness.mixers[0]!;
    const pose = mixer.existingAction(harness.clips.get("standing_idle")!)!;

    harness.controller.requestMotion("female_dance_i", lifecycleSpy());
    const femaleDance = mixer.existingAction(
      harness.clips.get("female_dance_i")!,
    )!;
    harness.controller.update(0.125);

    expect(harness.controller.snapshot.motion).toBe("female_dance_i");
    expect(pose.isRunning()).toBe(true);
    expect(femaleDance.isRunning()).toBe(true);
    expect(pose.getEffectiveWeight()).toBeCloseTo(0.5, 5);
    expect(femaleDance.getEffectiveWeight()).toBeCloseTo(0.5, 5);
    expect(femaleDance.clampWhenFinished).toBe(true);
    expect(harness.avatars.female.update).toHaveBeenCalledWith(0.125);

    harness.controller.update(0.125);

    expect(pose.isRunning()).toBe(false);
    expect(femaleDance.isRunning()).toBe(true);
    expect(femaleDance.getEffectiveWeight()).toBeCloseTo(1, 5);
  });

  it("serializes rapid requests and keeps only the latest pending motion", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const mixer = harness.mixers[0]!;

    harness.controller.requestMotion("female_dance_i", lifecycleSpy());
    harness.controller.update(0.125);
    harness.controller.requestMotion("standing_greeting", lifecycleSpy());
    harness.controller.requestMotion("quick_formal_bow", lifecycleSpy());
    harness.controller.update(0.125);

    const pose = mixer.existingAction(harness.clips.get("standing_idle")!)!;
    const femaleDance = mixer.existingAction(
      harness.clips.get("female_dance_i")!,
    )!;
    const standingGreeting = mixer.existingAction(harness.clips.get("standing_greeting")!)!;
    const quickFormalBow = mixer.existingAction(harness.clips.get("quick_formal_bow")!)!;
    expect(harness.controller.snapshot.motion).toBe("quick_formal_bow");
    expect(pose.isRunning()).toBe(false);
    expect(femaleDance.isRunning()).toBe(true);
    expect(standingGreeting.isRunning()).toBe(false);
    expect(quickFormalBow.isRunning()).toBe(true);

    harness.controller.update(0.25);

    expect(femaleDance.isRunning()).toBe(false);
    expect(standingGreeting.isRunning()).toBe(false);
    expect(quickFormalBow.isRunning()).toBe(true);
  });

  it("notifies when a queued transition actually starts", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");

    harness.controller.requestMotion("female_dance_i", lifecycleSpy());
    harness.controller.update(0.125);
    harness.controller.requestMotion("standing_greeting", lifecycleSpy());

    expect(harness.transitionStarts).toEqual(["female_dance_i"]);
    harness.controller.update(0.125);
    expect(harness.transitionStarts).toEqual([
      "female_dance_i",
      "standing_greeting",
    ]);
  });

  it("coalesces a duplicate request for the active one-shot", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const mixer = harness.mixers[0]!;

    harness.controller.requestMotion("female_dance_i", lifecycleSpy());
    harness.controller.update(0.25);
    harness.controller.update(1);
    const femaleDance = mixer.existingAction(
      harness.clips.get("female_dance_i")!,
    )!;
    const timeBeforeDuplicate = femaleDance.time;

    harness.controller.requestMotion("female_dance_i", lifecycleSpy());

    expect(femaleDance.time).toBe(timeBeforeDuplicate);
    expect(harness.controller.snapshot.motion).toBe("female_dance_i");
  });

  it("returns a completed one-shot to the previous persistent motion", async () => {
    const harness = createHarness();
    harness.durations.set("female_dance_i", 0.5);
    await harness.controller.initialize("female");
    const mixer = harness.mixers[0]!;
    const pose = mixer.existingAction(harness.clips.get("standing_idle")!)!;
    const femaleDance = mixer.existingAction(
      harness.clips.get("female_dance_i")!,
    )!;

    harness.controller.requestMotion("female_dance_i", lifecycleSpy());
    harness.controller.update(0.25);
    harness.controller.update(0.3);

    expect(harness.controller.snapshot.motion).toBe("standing_idle");
    expect(femaleDance.paused).toBe(true);
    expect(femaleDance.isScheduled()).toBe(true);
    expect(pose.isRunning()).toBe(true);

    harness.controller.update(0.25);

    expect(femaleDance.isRunning()).toBe(false);
    expect(pose.isRunning()).toBe(true);
  });

  it("notifies when a completed one-shot starts its return crossfade", async () => {
    const harness = createHarness();
    harness.durations.set("female_dance_i", 0.5);
    await harness.controller.initialize("female");

    harness.controller.requestMotion("female_dance_i", lifecycleSpy());
    harness.controller.update(0.25);
    harness.controller.update(0.3);

    expect(harness.transitionStarts).toEqual([
      "female_dance_i",
      "standing_idle",
    ]);
  });

  it("ignores a finished event from a superseded one-shot", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const mixer = harness.mixers[0]!;

    harness.controller.requestMotion("female_dance_i", lifecycleSpy());
    harness.controller.update(0.25);
    const femaleDance = mixer.existingAction(
      harness.clips.get("female_dance_i")!,
    )!;
    harness.controller.requestMotion("standing_greeting", lifecycleSpy());
    mixer.dispatchEvent({ type: "finished", action: femaleDance, direction: 1 });
    harness.controller.update(0.25);

    expect(harness.controller.snapshot.motion).toBe("standing_greeting");
  });

  it("resets a replacement avatar and ignores finished events from its old mixer", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const oldMixer = harness.mixers[0]!;

    harness.controller.requestMotion("female_dance_i", lifecycleSpy());
    harness.controller.update(0.25);
    const oldGreeting = oldMixer.existingAction(
      harness.clips.get("female_dance_i")!,
    )!;

    await harness.controller.switchAvatar("male");
    const newMixer = harness.mixers[1]!;
    const newPose = newMixer.existingAction(harness.clips.get("standing_idle")!)!;
    oldMixer.dispatchEvent({
      type: "finished",
      action: oldGreeting,
      direction: 1,
    });
    harness.controller.update(0.25);

    expect(harness.controller.snapshot.motion).toBe("standing_idle");
    expect(oldGreeting.isRunning()).toBe(false);
    expect(newPose.isRunning()).toBe(true);
  });

  it("keeps a pending one-shot when the fading target is requested again", async () => {
    const harness = createHarness();
    harness.durations.set("female_dance_i", 0.5);
    await harness.controller.initialize("female");

    harness.controller.requestMotion("female_dance_i", lifecycleSpy());
    harness.controller.update(0.125);
    harness.controller.requestMotion("standing_greeting", lifecycleSpy());
    expect(
      harness.controller.requestMotion("female_dance_i", lifecycleSpy()),
    ).toBe(false);
    harness.controller.update(0.125);
    harness.controller.update(0.3);

    expect(harness.controller.snapshot.motion).toBe("standing_greeting");
  });

  it("stops, uncaches, removes, and disposes its active avatar exactly once", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const mixer = harness.mixers[0]!;
    const stopAllAction = vi.spyOn(mixer, "stopAllAction");
    const uncacheRoot = vi.spyOn(mixer, "uncacheRoot");
    const removeEventListener = vi.spyOn(mixer, "removeEventListener");

    harness.controller.dispose();
    harness.controller.dispose();

    expect(stopAllAction).toHaveBeenCalledOnce();
    expect(uncacheRoot).toHaveBeenCalledOnce();
    expect(uncacheRoot).toHaveBeenCalledWith(harness.avatars.female.scene);
    expect(removeEventListener).toHaveBeenCalledOnce();
    expect(harness.scene.children).toEqual([]);
    expect(harness.disposed).toEqual([harness.avatars.female]);
    expect(harness.controller.snapshot).toEqual({
      avatar: null,
      requestedAvatar: null,
      motion: null,
      loading: false,
      error: null,
    });
  });
});
