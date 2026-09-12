import type { OneShotMotionId } from "./catalog";

export interface WeightedMotion {
  motion: OneShotMotionId;
  weight: number;
}

export const MOTION_POOLS = {
  pointerEntry: [
    { motion: "standing_greeting", weight: 5 },
    { motion: "quick_formal_bow", weight: 3 },
    { motion: "thankful", weight: 1 },
  ],
  restlessness: [
    { motion: "weight_shift", weight: 10 },
    { motion: "neck_stretching", weight: 4 },
    { motion: "looking_down", weight: 3 },
    { motion: "look_around", weight: 3 },
    { motion: "shoulder_rubbing", weight: 3 },
    { motion: "happy", weight: 2 },
    { motion: "looking_behind", weight: 1 },
    { motion: "listening_to_music", weight: 1 },
    { motion: "texting", weight: 1 },
    { motion: "bashful", weight: 1 },
  ],
  longWork: [
    { motion: "thinking", weight: 8 },
    { motion: "excited", weight: 1 },
  ],
  request: [],
  completion: [
    { motion: "acknowledging", weight: 8 },
    { motion: "nod", weight: 4 },
    { motion: "head_nod_yes", weight: 4 },
    { motion: "lengthy_head_nod", weight: 2 },
    { motion: "relieved_sigh", weight: 2 },
  ],
  failure: [
    { motion: "head_shake", weight: 8 },
    { motion: "shaking_head_no", weight: 4 },
    { motion: "reacting", weight: 2 },
    { motion: "pouting", weight: 1 },
  ],
  exceptionalSuccess: [
    { motion: "fist_pump", weight: 6 },
    { motion: "clapping", weight: 2 },
  ],
} as const satisfies Record<string, readonly WeightedMotion[]>;

export type MotionPoolId = keyof typeof MOTION_POOLS;

export type SemanticEventKind =
  | "turnCompleted" | "turnFailed" | "turnInterrupted"
  | "requestArrived" | "exceptionalSuccess";

export const SEMANTIC_EVENT_POOL = {
  requestArrived: "request",
  turnCompleted: "completion",
  turnFailed: "failure",
  exceptionalSuccess: "exceptionalSuccess",
} as const;

export function semanticPriority(kind: SemanticEventKind): number {
  switch (kind) {
    case "turnInterrupted": return 5;
    case "turnFailed": return 4;
    case "requestArrived": return 3;
    case "exceptionalSuccess": return 2;
    case "turnCompleted": return 1;
  }
}
