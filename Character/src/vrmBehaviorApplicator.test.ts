import { Group, Vector3 } from "three";
import type { VRM } from "@pixiv/three-vrm";
import { describe, expect, it, vi } from "vitest";

import {
  VrmBehaviorApplicator,
  type BehaviorMotionPort,
} from "./vrmBehaviorApplicator";

describe("VrmBehaviorApplicator", () => {
  it("stores persistent face and gaze state without requesting body motion", () => {
    const port = motionPort();
    const expressionManager = {
      resetValues: vi.fn(),
      setValue: vi.fn(),
    };
    const lookAt = { autoUpdate: true, lookAt: vi.fn() };
    const vrm = {
      scene: new Group(),
      expressionManager,
      lookAt,
    } as unknown as VRM;
    const applicator = new VrmBehaviorApplicator(port);

    applicator.applyPersistent({
      expression: "sad",
      expressionWeight: 0.35,
      gaze: "user",
      speaking: true,
    });
    applicator.applyProcedural({
      blinkWeight: 0.5,
      unattendedGaze: null,
      vowelWeight: 0.2,
      pointer: { x: 0.75, y: 0.25 },
    });
    applicator.applyTo(vrm);

    expect(port.playReaction).not.toHaveBeenCalled();
    expect(port.cancelReaction).not.toHaveBeenCalled();
    expect(expressionManager.resetValues).toHaveBeenCalledOnce();
    expect(expressionManager.setValue).toHaveBeenCalledWith("sad", 0.35);
    expect(expressionManager.setValue).toHaveBeenCalledWith("blink", 0.5);
    expect(expressionManager.setValue).toHaveBeenCalledWith("aa", 0.2);
    expect(lookAt.autoUpdate).toBe(false);
    expect(lookAt.lookAt).toHaveBeenCalledWith(expect.any(Vector3));
  });

  it("forwards the actual reaction lifecycle and acceptance result", () => {
    const port = motionPort();
    vi.mocked(port.playReaction).mockReturnValue(false);
    const applicator = new VrmBehaviorApplicator(port);
    const lifecycle = {
      started: vi.fn(),
      completed: vi.fn(),
      cancelled: vi.fn(),
    };

    expect(applicator.playReaction({ motion: "fist_pump" }, lifecycle)).toBe(false);
    applicator.cancelReaction();

    expect(port.playReaction).toHaveBeenCalledWith("fist_pump", lifecycle);
    expect(port.cancelReaction).toHaveBeenCalledWith();
  });

  it("uses centered user gaze instead of pointer or unattended gaze", () => {
    const lookAt = { autoUpdate: true, lookAt: vi.fn() };
    const vrm = {
      scene: new Group(),
      lookAt,
    } as unknown as VRM;
    const applicator = new VrmBehaviorApplicator(motionPort());

    applicator.applyPersistent({
      expression: "surprised",
      expressionWeight: 1,
      gaze: "user",
      speaking: false,
    });
    applicator.applyProcedural({
      blinkWeight: 0,
      unattendedGaze: { x: 0, y: 0 },
      vowelWeight: 0,
      pointer: { x: 0, y: 1 },
    });
    applicator.applyTo(vrm);

    const target = lookAt.lookAt.mock.calls[0]?.[0] as Vector3;
    expect(target.x).toBeCloseTo(0);
    expect(target.y).toBeCloseTo(1.625);
  });

  it("uses deterministic searching gaze while connecting", () => {
    const lookAt = { autoUpdate: true, lookAt: vi.fn() };
    const vrm = {
      scene: new Group(),
      lookAt,
    } as unknown as VRM;
    const applicator = new VrmBehaviorApplicator(motionPort());

    applicator.applyPersistent({
      expression: "searching",
      expressionWeight: 1,
      gaze: "searching",
      speaking: false,
    });
    applicator.applyProcedural({
      blinkWeight: 0,
      unattendedGaze: { x: 0, y: 1 },
      vowelWeight: 0,
      pointer: { x: 0, y: 1 },
    });
    applicator.applyTo(vrm);

    const target = lookAt.lookAt.mock.calls[0]?.[0] as Vector3;
    expect(target.x).toBeCloseTo(0.3);
    expect(target.y).toBeCloseTo(1.52);
  });
});

function motionPort(): BehaviorMotionPort {
  return {
    cancelReaction: vi.fn(),
    playReaction: vi.fn(() => true),
  };
}
