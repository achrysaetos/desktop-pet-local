import { describe, expect, it, vi } from "vitest";

import type { OneShotLifecycle } from "./animationController";
import {
  BehaviorDirector,
  pointerEasingFactor,
  type BehaviorReaction,
  type BehaviorSink,
  type PersistentBehavior,
  type ProceduralBehavior,
} from "./behaviorDirector";
import type { CharacterEvent, CharacterSnapshot } from "./protocol";

const EMPTY_AMBIENT_FRAME = {
  blinkWeight: 0,
  unattendedGaze: null,
  vowelWeight: 0,
};

describe("BehaviorDirector", () => {
  it.each([
    ["offline", false, "subdued", "ambient", 1],
    ["connecting", false, "searching", "searching", 1],
    ["needsFolder", false, "neutral", "user", 1],
    ["ready", false, "neutral", "ambient", 1],
    ["unknown", false, "neutral", "ambient", 1],
    ["working", false, "focused", "focused", 1],
    ["working", true, "focused", "focused", 1],
    ["needsApproval", false, "surprised", "user", 1],
    ["needsAttention", false, "surprised", "user", 1],
    ["needsInput", false, "surprised", "user", 1],
    ["error", false, "sad", "ambient", 0.35],
  ] as const)(
    "maps %s streaming=%s to persistent face and gaze behavior",
    (mode, isStreaming, expression, gaze, expressionWeight) => {
      const harness = createHarness();

      expect(
        harness.director.setSnapshot(makeSnapshot(1n, { mode, isStreaming })),
      ).toBe(true);

      expect(harness.persistent.at(-1)).toEqual({
        expression,
        expressionWeight,
        gaze,
        speaking: isStreaming,
      });
      expect(harness.reactions).toEqual([]);
    },
  );

  it.each([
    ["turnCompleted", "acknowledging"],
    ["turnFailed", "head_shake"],
    ["exceptionalSuccess", "fist_pump"],
  ] as const)("maps %s through its weighted pool", (kind, motion) => {
    const harness = createHarness({ random: () => 0 });
    harness.director.setSnapshot(makeSnapshot(1n, { contextEpoch: 4n }));

    expect(harness.director.dispatchEvent(makeEvent(1n, 4n, kind))).toBe(true);

    expect(harness.reactions[0]?.reaction.motion).toBe(motion);
    expect(harness.random).toHaveBeenCalledOnce();
  });

  it("consumes a request quietly when its approved pool is empty", () => {
    const harness = createHarness();
    harness.director.setSnapshot(makeSnapshot(1n));

    expect(
      harness.director.dispatchEvent(makeEvent(1n, 1n, "requestArrived")),
    ).toBe(true);

    expect(harness.reactions).toEqual([]);
    expect(harness.random).not.toHaveBeenCalled();
    expect(harness.director.hasActiveReaction).toBe(false);
  });

  it.each(["ambient", "dance", "semantic"] as const)(
    "does not preempt or queue over active %s work for a request with no approved motion",
    (activeClass) => {
      const harness = createHarness({ random: () => 0 });
      harness.director.setSnapshot(makeSnapshot(1n, {
        dancing: activeClass === "dance",
        mode: activeClass === "ambient" ? "ready" : "working",
      }));
      if (activeClass === "ambient") {
        harness.director.setPointer({ x: 0.5, y: 0.5 });
      } else if (activeClass === "semantic") {
        harness.director.dispatchEvent(makeEvent(1n, 1n, "turnCompleted"));
      }
      const reactionsBefore = harness.reactions.map(({ reaction }) => reaction.motion);
      const randomCallsBefore = harness.random.mock.calls.length;

      expect(
        harness.director.dispatchEvent(makeEvent(2n, 1n, "requestArrived")),
      ).toBe(true);

      expect(harness.cancelReaction).not.toHaveBeenCalled();
      expect(harness.reactions.map(({ reaction }) => reaction.motion))
        .toEqual(reactionsBefore);
      expect(harness.random).toHaveBeenCalledTimes(randomCallsBefore);
      expect(harness.director.hasActiveReaction).toBe(true);
      if (activeClass === "semantic") {
        harness.complete(0);
        expect(harness.reactions).toHaveLength(1);
      }
    },
  );

  it("treats interruption as quiet cancellation", () => {
    const harness = createHarness();
    harness.director.setSnapshot(makeSnapshot(1n, { contextEpoch: 4n }));
    harness.director.dispatchEvent(makeEvent(1n, 4n, "turnCompleted"));

    expect(
      harness.director.dispatchEvent(makeEvent(2n, 4n, "turnInterrupted")),
    ).toBe(true);

    expect(harness.cancelReaction).toHaveBeenCalledOnce();
    expect(harness.reactions).toHaveLength(1);
    expect(harness.random).toHaveBeenCalledOnce();
    expect(harness.director.hasActiveReaction).toBe(false);
  });

  it("retains only the highest-priority pending semantic event", () => {
    const harness = createHarness();
    harness.director.setSnapshot(makeSnapshot(1n));
    harness.director.dispatchEvent(makeEvent(1n, 1n, "turnCompleted"));
    harness.director.dispatchEvent(makeEvent(2n, 1n, "exceptionalSuccess"));
    harness.director.dispatchEvent(makeEvent(3n, 1n, "requestArrived"));
    harness.director.dispatchEvent(makeEvent(4n, 1n, "turnCompleted"));
    harness.director.dispatchEvent(makeEvent(5n, 1n, "turnFailed"));

    expect(harness.reactions.map(({ reaction }) => reaction.motion)).toEqual([
      "acknowledging",
    ]);
    harness.complete(0);
    expect(harness.reactions.map(({ reaction }) => reaction.motion)).toEqual([
      "acknowledging",
      "head_shake",
    ]);
    harness.complete(1);
    expect(harness.reactions).toHaveLength(2);
  });

  it("keeps only the newest equal-priority pending event", () => {
    const harness = createHarness();
    harness.director.setSnapshot(makeSnapshot(1n));
    harness.director.dispatchEvent(makeEvent(1n, 1n, "turnFailed"));
    harness.director.dispatchEvent(makeEvent(2n, 1n, "exceptionalSuccess"));
    harness.director.dispatchEvent(makeEvent(3n, 1n, "exceptionalSuccess"));

    harness.complete(0);
    harness.complete(1);

    expect(harness.reactions.map(({ reaction }) => reaction.motion)).toEqual([
      "head_shake",
      "fist_pump",
    ]);
  });

  it("accepts stale and future epochs while dropping their reactions", () => {
    const harness = createHarness();
    harness.director.setSnapshot(makeSnapshot(1n, { contextEpoch: 4n }));

    expect(
      harness.director.dispatchEvent(makeEvent(1n, 3n, "turnFailed")),
    ).toBe(true);
    expect(
      harness.director.dispatchEvent(makeEvent(2n, 5n, "requestArrived")),
    ).toBe(true);

    expect(harness.reactions).toEqual([]);
    expect(harness.random).not.toHaveBeenCalled();
  });

  it("cancels active and pending semantic work when the context changes", () => {
    const harness = createHarness();
    harness.director.setSnapshot(makeSnapshot(1n, { contextEpoch: 7n }));
    harness.director.dispatchEvent(makeEvent(1n, 7n, "turnCompleted"));
    harness.director.dispatchEvent(makeEvent(2n, 7n, "turnFailed"));

    harness.director.setSnapshot(makeSnapshot(2n, { contextEpoch: 8n }));

    expect(harness.cancelReaction).toHaveBeenCalledOnce();
    expect(harness.director.hasActiveReaction).toBe(false);
    harness.complete(0);
    expect(harness.reactions).toHaveLength(1);
    expect(
      harness.director.dispatchEvent(makeEvent(3n, 8n, "turnCompleted")),
    ).toBe(true);
    expect(harness.reactions.at(-1)?.reaction.motion).toBe("acknowledging");
  });

  it("cancels body work and suppresses selection while Reduced Motion is active", () => {
    const harness = createHarness();
    harness.director.setSnapshot(makeSnapshot(1n));
    harness.director.dispatchEvent(makeEvent(1n, 1n, "turnCompleted"));
    harness.director.dispatchEvent(makeEvent(2n, 1n, "turnFailed"));

    harness.director.setSnapshot(makeSnapshot(2n, { reducedMotion: true }));
    expect(harness.cancelReaction).toHaveBeenCalledOnce();
    expect(harness.director.hasActiveReaction).toBe(false);
    expect(
      harness.director.dispatchEvent(makeEvent(3n, 1n, "exceptionalSuccess")),
    ).toBe(true);
    expect(harness.reactions).toHaveLength(1);
    expect(harness.random).toHaveBeenCalledOnce();
  });

  it("drops pending and new work while suspended without cancelling active playback", () => {
    const harness = createHarness();
    harness.director.setSnapshot(makeSnapshot(1n));
    harness.director.dispatchEvent(makeEvent(1n, 1n, "turnCompleted"));
    harness.director.dispatchEvent(makeEvent(2n, 1n, "turnFailed"));

    harness.director.setSnapshot(makeSnapshot(2n, {
      renderPolicy: "suspended",
    }));
    expect(
      harness.director.dispatchEvent(makeEvent(3n, 1n, "requestArrived")),
    ).toBe(true);

    expect(harness.cancelReaction).not.toHaveBeenCalled();
    expect(harness.director.hasActiveReaction).toBe(true);
    expect(harness.reactions).toHaveLength(1);
    harness.director.setSnapshot(makeSnapshot(3n));
    harness.complete(0);
    expect(harness.reactions).toHaveLength(1);
    expect(harness.director.hasActiveReaction).toBe(false);
  });

  it("preempts Dancing for semantic work and resumes it afterward", () => {
    const harness = createHarness({ random: () => 0 });
    harness.director.setSnapshot(makeSnapshot(1n, { dancing: true }));
    harness.start(0);

    harness.director.dispatchEvent(makeEvent(1n, 1n, "turnFailed"));

    expect(harness.cancelReaction).toHaveBeenCalledOnce();
    expect(harness.reactions.map(({ reaction }) => reaction.motion)).toEqual([
      "female_dance_i",
      "head_shake",
    ]);
    harness.cancel(0);
    expect(harness.director.hasActiveReaction).toBe(true);
    harness.complete(1);
    expect(harness.reactions.map(({ reaction }) => reaction.motion)).toEqual([
      "female_dance_i",
      "head_shake",
      "female_dance_ii",
    ]);
  });

  it("resumes Dancing once when preempting semantic playback is rejected", () => {
    const harness = createHarness({
      accepted: [true, false, true],
      random: () => 0,
    });
    harness.director.setSnapshot(makeSnapshot(1n, { dancing: true }));
    harness.start(0);

    harness.director.dispatchEvent(makeEvent(1n, 1n, "turnFailed"));

    expect(harness.cancelReaction).toHaveBeenCalledOnce();
    expect(harness.reactions.map(({ reaction }) => reaction.motion)).toEqual([
      "female_dance_i",
      "head_shake",
      "female_dance_ii",
    ]);
    expect(harness.random).toHaveBeenCalledTimes(3);
    expect(harness.director.hasActiveReaction).toBe(true);
    harness.cancel(0);
    expect(harness.director.hasActiveReaction).toBe(true);
  });

  it("cycles female dances without an immediate repeat", () => {
    const harness = createHarness({ random: () => 0 });
    harness.director.setSnapshot(makeSnapshot(1n, { dancing: true }));
    expect(harness.reactions[0]?.reaction.motion).toBe("female_dance_i");
    harness.start(0);
    harness.complete(0);

    expect(harness.reactions[1]?.reaction.motion).toBe("female_dance_ii");
  });

  it("cycles only male dances for a male avatar", () => {
    const harness = createHarness({ random: () => 0 });
    harness.director.setSnapshot(makeSnapshot(1n, {
      avatar: "male",
      dancing: true,
    }));

    expect(harness.reactions[0]?.reaction.motion).toBe("male_dance_i");
    harness.start(0);
    harness.complete(0);

    expect(harness.reactions[1]?.reaction.motion).toBe("male_dance_ii");
  });

  it("switches dance pools when the avatar changes", () => {
    const harness = createHarness({ random: () => 0 });
    harness.director.setSnapshot(makeSnapshot(1n, {
      avatar: "female",
      dancing: true,
    }));
    harness.start(0);

    harness.director.setSnapshot(makeSnapshot(2n, {
      avatar: "male",
      dancing: true,
    }));

    expect(harness.cancelReaction).toHaveBeenCalledOnce();
    expect(harness.reactions.map(({ reaction }) => reaction.motion)).toEqual([
      "female_dance_i",
      "male_dance_i",
    ]);
  });

  it("does not update no-repeat history until playback reports started", () => {
    const harness = createHarness({ random: () => 0 });
    harness.director.setSnapshot(makeSnapshot(1n));
    harness.director.dispatchEvent(makeEvent(1n, 1n, "turnCompleted"));
    expect(harness.reactions[0]?.reaction.motion).toBe("acknowledging");
    harness.director.dispatchEvent(makeEvent(2n, 1n, "turnInterrupted"));
    harness.start(0);

    harness.director.dispatchEvent(makeEvent(3n, 1n, "turnCompleted"));
    expect(harness.reactions[1]?.reaction.motion).toBe("acknowledging");
    harness.start(1);
    harness.complete(1);
    harness.director.dispatchEvent(makeEvent(4n, 1n, "turnCompleted"));
    expect(harness.reactions[2]?.reaction.motion).toBe("nod");
  });

  it("does not change history or retry when playback rejects a start attempt", () => {
    const harness = createHarness({ accepted: [false, true], random: () => 0 });
    harness.director.setSnapshot(makeSnapshot(1n));

    harness.director.dispatchEvent(makeEvent(1n, 1n, "turnCompleted"));
    expect(harness.director.hasActiveReaction).toBe(false);
    harness.director.dispatchEvent(makeEvent(2n, 1n, "turnCompleted"));

    expect(harness.reactions.map(({ reaction }) => reaction.motion)).toEqual([
      "acknowledging",
      "acknowledging",
    ]);
    expect(harness.random).toHaveBeenCalledTimes(2);
  });

  it("does not retry a rejected manual dance", () => {
    const harness = createHarness({ accepted: [false], random: () => 0 });

    harness.director.setSnapshot(makeSnapshot(1n, { dancing: true }));

    expect(harness.reactions.map(({ reaction }) => reaction.motion)).toEqual([
      "female_dance_i",
    ]);
    expect(harness.random).toHaveBeenCalledOnce();
    expect(harness.director.hasActiveReaction).toBe(false);
  });

  it("preserves semantic work across persistent face and renderer-only changes", () => {
    const harness = createHarness();
    harness.director.setSnapshot(makeSnapshot(1n));
    harness.director.dispatchEvent(makeEvent(1n, 1n, "turnFailed"));

    harness.director.setSnapshot(makeSnapshot(2n, {
      mode: "working",
      isStreaming: true,
      renderPolicy: "idle",
      scale: "large",
    }));

    expect(harness.cancelReaction).not.toHaveBeenCalled();
    expect(harness.director.hasActiveReaction).toBe(true);
  });

  it("cancels active work before a same-revision persistent replay", () => {
    const harness = createHarness();
    const snapshot = makeSnapshot(10n);
    harness.director.setSnapshot(snapshot);
    harness.director.dispatchEvent(makeEvent(1n, 1n, "turnCompleted"));
    harness.director.dispatchEvent(makeEvent(2n, 1n, "turnFailed"));

    expect(harness.director.replaySnapshot(snapshot)).toBe(true);

    expect(harness.cancelReaction).toHaveBeenCalledOnce();
    expect(harness.director.hasActiveReaction).toBe(false);
    harness.complete(0);
    expect(harness.reactions).toHaveLength(1);
  });

  it("reports active reaction state for adaptive frame scheduling", () => {
    const harness = createHarness();
    harness.director.setSnapshot(makeSnapshot(1n));

    expect(harness.director.hasActiveReaction).toBe(false);
    harness.director.dispatchEvent(makeEvent(1n, 1n, "turnCompleted"));
    expect(harness.director.hasActiveReaction).toBe(true);
    harness.complete(0);
    expect(harness.director.hasActiveReaction).toBe(false);
  });

  it("ignores stale lifecycle callbacks after disposal", () => {
    const harness = createHarness();
    harness.director.setSnapshot(makeSnapshot(1n));
    harness.director.dispatchEvent(makeEvent(1n, 1n, "turnCompleted"));

    harness.director.dispose();
    harness.complete(0);
    harness.cancel(0);

    expect(harness.cancelReaction).toHaveBeenCalledOnce();
    expect(harness.director.hasActiveReaction).toBe(false);
    expect(harness.reactions).toHaveLength(1);
  });

  it("eases pointer following by 1-exp(-8*delta) and disables it for Reduced Motion", () => {
    const harness = createHarness();
    harness.director.setSnapshot(makeSnapshot(1n));
    harness.director.setPointer({ x: 1, y: 0 });
    harness.director.tick(0.125, {
      blinkWeight: 0.5,
      unattendedGaze: null,
      vowelWeight: 0.2,
    });

    const factor = 1 - Math.exp(-1);
    expect(pointerEasingFactor(0.125)).toBeCloseTo(factor);
    expect(harness.procedural.at(-1)).toEqual({
      blinkWeight: 0.5,
      pointer: {
        x: 0.5 + 0.5 * factor,
        y: 0.5 - 0.5 * factor,
      },
      unattendedGaze: null,
      vowelWeight: 0.2,
    });

    harness.director.setSnapshot(makeSnapshot(2n, { reducedMotion: true }));
    harness.director.tick(0.125, {
      blinkWeight: 0.25,
      unattendedGaze: { x: 1, y: 1 },
      vowelWeight: 0.2,
    });
    expect(harness.procedural.at(-1)).toMatchObject({
      blinkWeight: 0.25,
      pointer: null,
      unattendedGaze: null,
    });
  });

  it("greets on eligible null-to-present entry and enforces a start-based cooldown", () => {
    const harness = createHarness({ now: 0, random: () => 0 });
    harness.director.setSnapshot(makeSnapshot(1n, { mode: "ready" }));

    harness.director.setPointer({ x: 0.5, y: 0.5 });
    expect(harness.reactions.at(-1)?.reaction.motion).toBe("standing_greeting");
    harness.start(0);
    harness.complete(0);

    harness.director.setPointer(null);
    harness.clock.now = 119_999;
    harness.director.setPointer({ x: 0.6, y: 0.5 });
    expect(harness.reactions).toHaveLength(1);
    harness.director.setPointer(null);
    harness.clock.now = 120_000;
    harness.director.setPointer({ x: 0.6, y: 0.5 });
    expect(harness.reactions.map(({ reaction }) => reaction.motion)).toEqual([
      "standing_greeting",
      "quick_formal_bow",
    ]);
  });

  it("does not greet for pointer movement after the cooldown expires", () => {
    const harness = createHarness({ now: 0, random: () => 0 });
    harness.director.setSnapshot(makeSnapshot(1n));
    harness.director.setPointer({ x: 0.5, y: 0.5 });
    harness.start(0);
    harness.complete(0);

    harness.clock.now = 120_000;
    harness.director.setPointer({ x: 0.6, y: 0.5 });

    expect(harness.reactions).toHaveLength(1);
  });

  it("does not cool down or retry a pointer greeting that never starts", () => {
    const harness = createHarness({ accepted: [false, true], random: () => 0 });
    harness.director.setSnapshot(makeSnapshot(1n));

    harness.director.setPointer({ x: 0.5, y: 0.5 });
    harness.director.setPointer(null);
    harness.director.setPointer({ x: 0.6, y: 0.5 });

    expect(harness.reactions.map(({ reaction }) => reaction.motion)).toEqual([
      "standing_greeting",
      "standing_greeting",
    ]);
    expect(harness.director.hasActiveReaction).toBe(true);
  });

  it.each([
    ["working", { mode: "working" }],
    ["Reduced Motion", { reducedMotion: true }],
    ["Dancing", { dancing: true }],
    ["suspension", { renderPolicy: "suspended" }],
  ] as const)("suppresses pointer greetings during %s", (_label, overrides) => {
    const harness = createHarness({ random: () => 0 });
    harness.director.setSnapshot(makeSnapshot(1n, overrides));
    const reactionsBeforeEntry = harness.reactions.length;

    harness.director.setPointer({ x: 0.5, y: 0.5 });

    expect(harness.reactions).toHaveLength(reactionsBeforeEntry);
  });

  it("drops pointer greetings while semantic work is active or pending", () => {
    const harness = createHarness({ random: () => 0 });
    harness.director.setSnapshot(makeSnapshot(1n));
    harness.director.dispatchEvent(makeEvent(1n, 1n, "turnCompleted"));
    harness.director.dispatchEvent(makeEvent(2n, 1n, "turnFailed"));

    harness.director.setPointer({ x: 0.5, y: 0.5 });
    harness.complete(0);
    harness.complete(1);

    expect(harness.reactions.map(({ reaction }) => reaction.motion)).toEqual([
      "acknowledging",
      "head_shake",
    ]);
  });

  it("requires one continuous four-to-six minute quiet interval", () => {
    const harness = createHarness({ now: 0, random: () => 0 });
    harness.director.setSnapshot(makeSnapshot(1n, { mode: "ready" }));

    harness.tickAt(239_999);
    expect(harness.reactions).toEqual([]);
    harness.tickAt(240_000);
    expect(harness.reactions.at(-1)?.reaction.motion).toBe("weight_shift");
  });

  it("reaches the six-minute integer boundary at the top of the restlessness range", () => {
    const samples = [1 - Number.EPSILON, 0];
    const harness = createHarness({
      now: 0,
      random: () => samples.shift() ?? 0,
    });
    harness.director.setSnapshot(makeSnapshot(1n));

    harness.tickAt(359_999);
    expect(harness.reactions).toEqual([]);
    harness.tickAt(360_000);
    expect(harness.reactions.at(-1)?.reaction.motion).toBe("weight_shift");
  });

  it("restarts quiet eligibility after the pointer leaves", () => {
    const harness = createHarness({ now: 0, random: () => 0 });
    harness.director.setSnapshot(makeSnapshot(1n));
    harness.tickAt(100_000);
    harness.director.setPointer({ x: 0.5, y: 0.5 });
    harness.start(0);
    harness.complete(0);

    harness.director.setPointer(null);
    harness.tickAt(339_999);
    expect(harness.reactions).toHaveLength(1);
    harness.tickAt(340_000);
    expect(harness.reactions.at(-1)?.reaction.motion).toBe("weight_shift");
  });

  it.each([
    ["a non-ready mode", { mode: "working" }, { mode: "ready" }],
    ["Dancing", { dancing: true }, { dancing: false }],
    ["Reduced Motion", { reducedMotion: true }, { reducedMotion: false }],
    ["suspension", { renderPolicy: "suspended" }, { renderPolicy: "active" }],
  ] as const)(
    "discards the restlessness deadline across %s",
    (_label, disqualifying, restored) => {
      const harness = createHarness({ now: 0, random: () => 0 });
      harness.director.setSnapshot(makeSnapshot(1n));
      harness.tickAt(100_000);
      harness.director.setSnapshot(makeSnapshot(2n, disqualifying));
      harness.clock.now = 200_000;
      harness.director.setSnapshot(makeSnapshot(3n, restored));
      const reactionsAfterRestore = harness.reactions.length;

      harness.tickAt(439_999);
      expect(harness.reactions).toHaveLength(reactionsAfterRestore);
      harness.tickAt(440_000);
      expect(harness.reactions.at(-1)?.reaction.motion).toBe("weight_shift");
    },
  );

  it("restarts quiet eligibility only after active and pending work settle", () => {
    const harness = createHarness({ now: 0, random: () => 0 });
    harness.director.setSnapshot(makeSnapshot(1n));
    harness.tickAt(100_000);
    harness.director.dispatchEvent(makeEvent(1n, 1n, "turnCompleted"));
    harness.director.dispatchEvent(makeEvent(2n, 1n, "turnFailed"));
    harness.clock.now = 150_000;
    harness.complete(0);
    harness.complete(1);
    harness.tickAt(150_000);

    harness.tickAt(389_999);
    expect(harness.reactions).toHaveLength(2);
    harness.tickAt(390_000);
    expect(harness.reactions.at(-1)?.reaction.motion).toBe("weight_shift");
  });

  it("drops a rejected restlessness opportunity without an immediate retry", () => {
    const harness = createHarness({ accepted: [false], now: 0, random: () => 0 });
    harness.director.setSnapshot(makeSnapshot(1n));

    harness.tickAt(240_000);
    harness.tickAt(240_001);

    expect(harness.reactions).toHaveLength(1);
    expect(harness.director.hasActiveReaction).toBe(false);
  });

  it("thinks once after twenty-five continuous silent work seconds per epoch", () => {
    const harness = createHarness({ now: 0, random: () => 0 });
    harness.director.setSnapshot(makeSnapshot(1n, {
      contextEpoch: 8n,
      mode: "working",
      isStreaming: false,
    }));

    harness.tickAt(24_999);
    expect(harness.reactions).toEqual([]);
    harness.tickAt(25_000);
    expect(harness.reactions.at(-1)?.reaction.motion).toBe("thinking");
    harness.complete(0);
    harness.tickAt(60_000);
    expect(harness.reactions).toHaveLength(1);
  });

  it.each([
    ["streaming", { mode: "working", isStreaming: true }],
    ["leaving work", { mode: "ready" }],
    ["Dancing", { mode: "working", dancing: true }],
    ["Reduced Motion", { mode: "working", reducedMotion: true }],
    ["suspension", { mode: "working", renderPolicy: "suspended" }],
  ] as const)("restarts long-work time after %s", (_label, disqualifying) => {
    const harness = createHarness({ now: 0, random: () => 0 });
    harness.director.setSnapshot(makeSnapshot(1n, { mode: "working" }));
    harness.tickAt(20_000);
    harness.director.setSnapshot(makeSnapshot(2n, disqualifying));
    harness.clock.now = 30_000;
    harness.director.setSnapshot(makeSnapshot(3n, { mode: "working" }));
    const reactionsAfterResume = harness.reactions.length;

    harness.tickAt(54_999);
    expect(harness.reactions).toHaveLength(reactionsAfterResume);
    harness.tickAt(55_000);
    expect(harness.reactions.at(-1)?.reaction.motion).toBe("thinking");
  });

  it("consumes a long-work opportunity that crosses while body work is busy", () => {
    const harness = createHarness({ now: 0, random: () => 0 });
    harness.director.setSnapshot(makeSnapshot(1n, {
      contextEpoch: 8n,
      mode: "working",
    }));
    harness.clock.now = 20_000;
    harness.director.dispatchEvent(makeEvent(1n, 8n, "turnCompleted"));

    harness.tickAt(25_000);
    harness.complete(0);
    harness.tickAt(60_000);
    expect(harness.reactions).toHaveLength(1);

    harness.director.setSnapshot(makeSnapshot(2n, {
      contextEpoch: 9n,
      mode: "working",
    }));
    harness.tickAt(84_999);
    expect(harness.reactions).toHaveLength(1);
    harness.tickAt(85_000);
    expect(harness.reactions.at(-1)?.reaction.motion).toBe("thinking");
  });
});

function createHarness(options: {
  accepted?: boolean[];
  now?: number;
  random?: () => number;
} = {}) {
  const clock = {
    now: options.now ?? 0,
    nowMilliseconds: () => clock.now,
  };
  const random = vi.fn(options.random ?? (() => 0));
  const persistent: PersistentBehavior[] = [];
  const procedural: ProceduralBehavior[] = [];
  const reactions: Array<{
    reaction: BehaviorReaction;
    lifecycle: OneShotLifecycle;
  }> = [];
  const cancelReaction = vi.fn();
  const accepted = [...(options.accepted ?? [])];
  const sink: BehaviorSink = {
    applyPersistent: (behavior) => persistent.push(behavior),
    applyProcedural: (behavior) => procedural.push(behavior),
    cancelReaction,
    playReaction: (reaction, lifecycle) => {
      reactions.push({ reaction, lifecycle });
      return accepted.shift() ?? true;
    },
  };
  const director = new BehaviorDirector(sink, { clock, random });
  return {
    cancel: (index: number) => reactions[index]?.lifecycle.cancelled(),
    cancelReaction,
    clock,
    complete: (index: number) => reactions[index]?.lifecycle.completed(),
    director,
    persistent,
    procedural,
    random,
    reactions,
    start: (index: number) => reactions[index]?.lifecycle.started(),
    tickAt: (milliseconds: number) => {
      clock.now = milliseconds;
      director.tick(0, EMPTY_AMBIENT_FRAME);
    },
  };
}

function makeSnapshot(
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

function makeEvent(
  sequence: bigint,
  contextEpoch: bigint,
  kind: CharacterEvent["kind"],
): CharacterEvent {
  return { protocolVersion: 3, sequence, contextEpoch, kind };
}
