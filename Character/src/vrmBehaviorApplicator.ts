import { Vector3 } from "three";
import type { VRM } from "@pixiv/three-vrm";

import type { OneShotLifecycle } from "./animationController";
import type {
  BehaviorReaction,
  BehaviorSink,
  PersistentBehavior,
  ProceduralBehavior,
} from "./behaviorDirector";
import type { OneShotMotionId } from "./catalog";
import type { NormalizedPointer } from "./protocol";

export interface BehaviorMotionPort {
  playReaction(id: OneShotMotionId, lifecycle: OneShotLifecycle): boolean;
  cancelReaction(): void;
}

const DEFAULT_PERSISTENT: PersistentBehavior = {
  expression: "neutral",
  expressionWeight: 1,
  gaze: "ambient",
  speaking: false,
};
const DEFAULT_PROCEDURAL: ProceduralBehavior = {
  blinkWeight: 0,
  unattendedGaze: null,
  vowelWeight: 0,
  pointer: null,
};

export class VrmBehaviorApplicator implements BehaviorSink {
  private persistent = DEFAULT_PERSISTENT;
  private procedural = DEFAULT_PROCEDURAL;

  public constructor(private readonly motionPort: BehaviorMotionPort) {}

  public applyPersistent(behavior: PersistentBehavior): void {
    this.persistent = { ...behavior };
  }

  public applyProcedural(behavior: ProceduralBehavior): void {
    this.procedural = {
      ...behavior,
      pointer: behavior.pointer === null ? null : { ...behavior.pointer },
      unattendedGaze: behavior.unattendedGaze === null
        ? null
        : { ...behavior.unattendedGaze },
    };
  }

  public playReaction(
    reaction: BehaviorReaction,
    lifecycle: OneShotLifecycle,
  ): boolean {
    return this.motionPort.playReaction(reaction.motion, lifecycle);
  }

  public cancelReaction(): void {
    this.motionPort.cancelReaction();
  }

  public applyTo(vrm: VRM): void {
    const expressions = vrm.expressionManager;
    if (expressions !== undefined) {
      expressions.resetValues();
      applyStateExpression(expressions, this.persistent);
      expressions.setValue("blink", this.procedural.blinkWeight);
      expressions.setValue("aa", this.procedural.vowelWeight);
    }

    const lookAt = vrm.lookAt;
    if (lookAt === undefined) {
      return;
    }
    lookAt.autoUpdate = false;
    const target = gazeTarget(this.persistent, this.procedural);
    if (target === null) {
      lookAt.reset();
      return;
    }
    const worldTarget = new Vector3(
      (target.x - 0.5) * 2,
      1.4 + (0.5 - target.y) * 1.5,
      2.5,
    );
    vrm.scene.localToWorld(worldTarget);
    lookAt.lookAt(worldTarget);
  }
}

interface ExpressionWriter {
  setValue(name: string, weight: number): void;
}

function applyStateExpression(
  expressions: ExpressionWriter,
  persistent: PersistentBehavior,
): void {
  switch (persistent.expression) {
    case "sad":
      expressions.setValue("sad", persistent.expressionWeight);
      break;
    case "surprised":
      expressions.setValue("surprised", persistent.expressionWeight);
      break;
    case "subdued":
      expressions.setValue("relaxed", 0.15 * persistent.expressionWeight);
      break;
    case "searching":
      expressions.setValue("surprised", 0.15 * persistent.expressionWeight);
      break;
    case "focused":
      expressions.setValue("relaxed", 0.1 * persistent.expressionWeight);
      break;
    case "neutral":
      break;
  }
}

function gazeTarget(
  persistent: PersistentBehavior,
  procedural: ProceduralBehavior,
): NormalizedPointer | null {
  switch (persistent.gaze) {
    case "user":
      return { x: 0.5, y: 0.35 };
    case "focused":
      return { x: 0.5, y: 0.45 };
    case "searching":
      return { x: 0.65, y: 0.42 };
    case "ambient":
      return procedural.pointer ?? procedural.unattendedGaze;
  }
}
