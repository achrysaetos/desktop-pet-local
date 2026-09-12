import { describe, expect, it } from "vitest";
import { MOTION_POOLS } from "./behaviorPolicy";
import { selectWeightedMotion } from "./weightedMotionSelector";

describe("selectWeightedMotion", () => {
  it.each([
    [0, "standing_greeting"],
    [5 / 9, "quick_formal_bow"],
    [8 / 9, "thankful"],
  ] as const)("maps pointer boundary %s to %s", (random, expected) => {
    expect(selectWeightedMotion(MOTION_POOLS.pointerEntry, null, () => random))
      .toBe(expected);
  });

  it("filters the last-started motion only for pools of at least three", () => {
    expect(selectWeightedMotion(
      MOTION_POOLS.pointerEntry,
      "standing_greeting",
      () => 0,
    )).toBe("quick_formal_bow");
    expect(selectWeightedMotion(MOTION_POOLS.longWork, "thinking", () => 0))
      .toBe("thinking");
  });

  it("keeps the request pool empty after hand raising is quarantined", () => {
    expect(MOTION_POOLS.request).toEqual([]);
  });

  it("excludes the camera-clipped victory from exceptional success", () => {
    expect(MOTION_POOLS.exceptionalSuccess.map(({ motion }) => motion)).toEqual([
      "fist_pump",
      "clapping",
    ]);
  });

  it.each([-0.1, 1, Number.NaN])("rejects invalid random value %s", (value) => {
    expect(() => selectWeightedMotion(MOTION_POOLS.completion, null, () => value))
      .toThrow("random");
  });
});
