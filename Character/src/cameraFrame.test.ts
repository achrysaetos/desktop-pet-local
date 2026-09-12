import { Box3, MathUtils, PerspectiveCamera, Vector3 } from "three";
import { describe, expect, it } from "vitest";

import { computeCameraFrame, framePerspectiveCamera } from "./cameraFrame";

describe("computeCameraFrame", () => {
  it("uses exact avatar bounds by default while retaining depth clearance", () => {
    const bounds = new Box3(
      new Vector3(-0.5, 0, -0.5),
      new Vector3(0.5, 2, 0.5),
    );

    const frame = computeCameraFrame(bounds, 30, 1);
    const expectedFit = 1 / Math.tan(MathUtils.degToRad(15));

    expect(frame.target.toArray()).toEqual([0, 1, 0]);
    expect(frame.distance).toBeCloseTo(expectedFit + 0.5, 10);
  });

  it("uses horizontal fit when the viewport is narrow", () => {
    const bounds = new Box3(
      new Vector3(-1, 0, -0.25),
      new Vector3(1, 1, 0.25),
    );

    const frame = computeCameraFrame(bounds, 30, 0.5, 1);
    const horizontalFit = 1 / (Math.tan(MathUtils.degToRad(15)) * 0.5);

    expect(frame.distance).toBeCloseTo(horizontalFit + 0.25, 10);
  });

  it("refits the same bounds after the camera aspect becomes narrower", () => {
    const bounds = new Box3(
      new Vector3(-0.75, 0, -0.25),
      new Vector3(0.75, 2, 0.25),
    );
    const camera = new PerspectiveCamera(30, 2, 0.01, 100);

    const wide = framePerspectiveCamera(camera, bounds);
    camera.aspect = 0.4;
    const narrow = framePerspectiveCamera(camera, bounds);

    expect(narrow.distance).toBeGreaterThan(wide.distance);
    expect(camera.position.z - narrow.target.z).toBeCloseTo(narrow.distance);
  });

  it("rejects empty or degenerate bounds", () => {
    expect(() => computeCameraFrame(new Box3(), 30, 1)).toThrow(
      "Cannot frame empty avatar bounds",
    );
    expect(() =>
      computeCameraFrame(
        new Box3(new Vector3(1, 1, 1), new Vector3(1, 1, 1)),
        30,
        1,
      ),
    ).toThrow("Cannot frame empty avatar bounds");
  });
});
