import { Box3, MathUtils, Vector3 } from "three";
import type { PerspectiveCamera } from "three";

export interface CameraFrame {
  target: Vector3;
  distance: number;
}

export function computeCameraFrame(
  bounds: Box3,
  verticalFovDegrees: number,
  aspect: number,
  margin = 1,
): CameraFrame {
  const size = bounds.getSize(new Vector3());
  if (bounds.isEmpty() || size.lengthSq() <= Number.EPSILON) {
    throw new Error("Cannot frame empty avatar bounds");
  }
  if (
    !Number.isFinite(verticalFovDegrees) ||
    verticalFovDegrees <= 0 ||
    verticalFovDegrees >= 180 ||
    !Number.isFinite(aspect) ||
    aspect <= 0 ||
    !Number.isFinite(margin) ||
    margin <= 0
  ) {
    throw new Error("Cannot frame avatar with invalid camera parameters");
  }

  const halfFovTangent = Math.tan(
    MathUtils.degToRad(verticalFovDegrees / 2),
  );
  const heightDistance = size.y / 2 / halfFovTangent;
  const widthDistance = size.x / 2 / (halfFovTangent * aspect);

  return {
    target: bounds.getCenter(new Vector3()),
    distance:
      Math.max(heightDistance, widthDistance) * margin + size.z / 2,
  };
}

export function framePerspectiveCamera(
  camera: PerspectiveCamera,
  bounds: Box3,
): CameraFrame {
  const frame = computeCameraFrame(bounds, camera.fov, camera.aspect);

  camera.position.set(
    frame.target.x,
    frame.target.y,
    frame.target.z + frame.distance,
  );
  camera.near = Math.max(0.01, frame.distance / 100);
  camera.far = Math.max(100, frame.distance * 10);
  camera.lookAt(frame.target);
  camera.updateProjectionMatrix();
  return frame;
}
