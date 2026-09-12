import { describe, expect, it } from "vitest";

import {
  AVATARS,
  MOTIONS,
  ONE_SHOT_MOTION_IDS,
  PERSISTENT_MOTION_ID,
  QUARANTINED_MOTIONS,
  persistentMotionFor,
} from "./catalog";

describe("production character catalog", () => {
  it("declares the accepted production catalog and quarantines rejected motions", () => {
    expect(AVATARS.map(({ id }) => id)).toEqual(["female", "male"]);
    expect(MOTIONS).toHaveLength(34);
    expect(MOTIONS[0]).toEqual({
      id: "standing_idle",
      label: "Standard Idle",
      path: "motions-v2/Standard Idle.vrma",
      role: "persistent",
      loop: "repeat",
    });
    expect(QUARANTINED_MOTIONS.map(({ id }) => id)).toEqual([
      "hand_raising",
      "victory",
      "idle_transition",
    ]);
    expect(PERSISTENT_MOTION_ID).toBe("standing_idle");
    expect(ONE_SHOT_MOTION_IDS).toHaveLength(33);
  });

  it("uses standing idle for all supported persistent requests", () => {
    expect(persistentMotionFor("talking")).toBe("standing_idle");
    expect(persistentMotionFor("standing_idle")).toBe("standing_idle");
  });
});
