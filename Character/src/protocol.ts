export type CharacterMode =
  | "offline"
  | "connecting"
  | "needsFolder"
  | "ready"
  | "working"
  | "needsApproval"
  | "needsInput"
  | "needsAttention"
  | "unknown"
  | "error";

export type RenderPolicy = "active" | "idle" | "suspended";
export type CharacterAvatar = "female" | "male";
export type CharacterScale = "small" | "medium" | "large";

export interface CharacterSnapshot {
  protocolVersion: 3;
  revision: bigint;
  contextEpoch: bigint;
  mode: CharacterMode;
  isStreaming: boolean;
  hasActiveTool: boolean;
  reducedMotion: boolean;
  renderPolicy: RenderPolicy;
  avatar: CharacterAvatar;
  scale: CharacterScale;
  dancing: boolean;
}

export type CharacterEventKind =
  | "turnCompleted"
  | "turnFailed"
  | "turnInterrupted"
  | "requestArrived"
  | "exceptionalSuccess";

export interface CharacterEvent {
  protocolVersion: 3;
  sequence: bigint;
  contextEpoch: bigint;
  kind: CharacterEventKind;
}

export interface NormalizedPointer {
  x: number;
  y: number;
}

const MODES: readonly CharacterMode[] = [
  "offline",
  "connecting",
  "needsFolder",
  "ready",
  "working",
  "needsApproval",
  "needsInput",
  "needsAttention",
  "unknown",
  "error",
];
const RENDER_POLICIES: readonly RenderPolicy[] = ["active", "idle", "suspended"];
const AVATARS: readonly CharacterAvatar[] = ["female", "male"];
const SCALES: readonly CharacterScale[] = ["small", "medium", "large"];
const EVENT_KINDS: readonly CharacterEventKind[] = [
  "turnCompleted",
  "turnFailed",
  "turnInterrupted",
  "requestArrived",
  "exceptionalSuccess",
];
const DECIMAL_ID = /^(?:0|[1-9][0-9]*)$/;
const MAX_UINT64 = 18_446_744_073_709_551_615n;

export function parseCharacterSnapshot(value: unknown): CharacterSnapshot | null {
  if (
    !hasExactKeys(value, [
      "protocolVersion",
      "revision",
      "contextEpoch",
      "mode",
      "isStreaming",
      "hasActiveTool",
      "reducedMotion",
      "renderPolicy",
      "avatar",
      "scale",
      "dancing",
    ]) ||
    value.protocolVersion !== 3 ||
    !isDecimalId(value.revision) ||
    !isDecimalId(value.contextEpoch) ||
    !isOneOf(value.mode, MODES) ||
    typeof value.isStreaming !== "boolean" ||
    typeof value.hasActiveTool !== "boolean" ||
    typeof value.reducedMotion !== "boolean" ||
    !isOneOf(value.renderPolicy, RENDER_POLICIES) ||
    !isOneOf(value.avatar, AVATARS) ||
    !isOneOf(value.scale, SCALES) ||
    typeof value.dancing !== "boolean"
  ) {
    return null;
  }

  return {
    protocolVersion: 3,
    revision: BigInt(value.revision),
    contextEpoch: BigInt(value.contextEpoch),
    mode: value.mode,
    isStreaming: value.isStreaming,
    hasActiveTool: value.hasActiveTool,
    reducedMotion: value.reducedMotion,
    renderPolicy: value.renderPolicy,
    avatar: value.avatar,
    scale: value.scale,
    dancing: value.dancing,
  };
}

export function parseCharacterEvent(value: unknown): CharacterEvent | null {
  if (
    !hasExactKeys(value, [
      "protocolVersion",
      "sequence",
      "contextEpoch",
      "kind",
    ]) ||
    value.protocolVersion !== 3 ||
    !isDecimalId(value.sequence) ||
    !isDecimalId(value.contextEpoch) ||
    !isOneOf(value.kind, EVENT_KINDS)
  ) {
    return null;
  }

  return {
    protocolVersion: 3,
    sequence: BigInt(value.sequence),
    contextEpoch: BigInt(value.contextEpoch),
    kind: value.kind,
  };
}

export function parsePointer(value: unknown): NormalizedPointer | null | undefined {
  if (value === null) {
    return null;
  }
  if (
    !hasExactKeys(value, ["x", "y"]) ||
    !isNormalizedCoordinate(value.x) ||
    !isNormalizedCoordinate(value.y)
  ) {
    return undefined;
  }
  return { x: value.x, y: value.y };
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function hasExactKeys<K extends string>(
  value: unknown,
  keys: readonly K[],
): value is Record<K, unknown> {
  if (!isRecord(value)) {
    return false;
  }
  const actualKeys = Object.keys(value);
  return (
    actualKeys.length === keys.length &&
    keys.every((key) => Object.prototype.hasOwnProperty.call(value, key))
  );
}

function isDecimalId(value: unknown): value is string {
  return (
    typeof value === "string" &&
    DECIMAL_ID.test(value) &&
    BigInt(value) <= MAX_UINT64
  );
}

function isOneOf<const T extends string>(
  value: unknown,
  values: readonly T[],
): value is T {
  return typeof value === "string" && values.some((candidate) => candidate === value);
}

function isNormalizedCoordinate(value: unknown): value is number {
  return (
    typeof value === "number" &&
    Number.isFinite(value) &&
    value >= 0 &&
    value <= 1
  );
}
