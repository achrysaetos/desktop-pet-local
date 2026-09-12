import { describe, expect, it } from "vitest";

import {
  AVATARS,
  danceMotionsForAvatar,
  isMotionCompatibleWithAvatar,
  MOTIONS,
  motionDefinitionsForAvatar,
  ONE_SHOT_MOTION_IDS,
  PERSISTENT_MOTION_ID,
  QUARANTINED_MOTIONS,
  persistentMotionFor,
} from "./catalog";

describe("asset catalog", () => {
  it("contains exactly the two supplied avatars", () => {
    expect(AVATARS).toEqual([
      { id: "female", label: "Female", path: "models/female.vrm" },
      { id: "male", label: "Male", path: "models/male.vrm" },
    ]);
  });

  it("contains the production and quarantined motion inventory", () => {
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
    expect(persistentMotionFor("talking")).toBe("standing_idle");
  });

  it("derives disjoint avatar-specific dance pools from manifest metadata", () => {
    expect(danceMotionsForAvatar("female").map(({ id }) => id)).toEqual([
      "female_dance_i",
      "female_dance_ii",
      "female_dance_iii",
      "female_dance_iv",
      "female_dance_v",
    ]);
    expect(danceMotionsForAvatar("male").map(({ id }) => id)).toEqual([
      "male_dance_i",
      "male_dance_ii",
    ]);
  });

  it("keeps shared motions compatible while separating specialized dances", () => {
    expect(isMotionCompatibleWithAvatar("standing_idle", "female")).toBe(true);
    expect(isMotionCompatibleWithAvatar("standing_idle", "male")).toBe(true);
    expect(isMotionCompatibleWithAvatar("female_dance_i", "female")).toBe(true);
    expect(isMotionCompatibleWithAvatar("female_dance_i", "male")).toBe(false);
    expect(isMotionCompatibleWithAvatar("male_dance_i", "male")).toBe(true);
    expect(isMotionCompatibleWithAvatar("male_dance_i", "female")).toBe(false);

    expect(
      motionDefinitionsForAvatar("female").some(({ id }) => id === "male_dance_i"),
    ).toBe(false);
    expect(
      motionDefinitionsForAvatar("male").some(({ id }) => id === "female_dance_i"),
    ).toBe(false);
  });
});
