import { describe, expect, it } from "vitest";

import {
  parseCharacterEvent,
  parseCharacterSnapshot,
  parsePointer,
} from "./protocol";

const snapshot = {
  protocolVersion: 3,
  revision: "18446744073709551615",
  contextEpoch: "7",
  mode: "ready",
  isStreaming: false,
  hasActiveTool: false,
  reducedMotion: false,
  renderPolicy: "active",
  avatar: "female",
  scale: "medium",
  dancing: true,
} as const;

const events = [
  "turnCompleted",
  "turnFailed",
  "turnInterrupted",
  "requestArrived",
  "exceptionalSuccess",
].map((kind, sequence) => ({
  protocolVersion: 3,
  sequence: String(sequence),
  contextEpoch: "7",
  kind,
}));
const completedEvent = events[0]!;
const exceptionalEvent = events[4]!;

describe("character protocol", () => {
  it("strictly parses a snapshot and converts canonical UInt64 fields to bigint", () => {
    expect(parseCharacterSnapshot(snapshot)).toEqual({
      ...snapshot,
      revision: 18446744073709551615n,
      contextEpoch: 7n,
    });
  });

  it.each([
    ["unknown key", { ...snapshot, taskTitle: "secret" }],
    ["missing key", without(snapshot, "scale")],
    ["missing dancing", without(snapshot, "dancing")],
    ["protocol v2", { ...snapshot, protocolVersion: 2 }],
    ["bad revision", { ...snapshot, revision: "01" }],
    ["signed revision", { ...snapshot, revision: "+1" }],
    ["whitespace revision", { ...snapshot, revision: " 1" }],
    ["overflow revision", { ...snapshot, revision: "18446744073709551616" }],
    ["missing context epoch", without(snapshot, "contextEpoch")],
    ["bad context epoch", { ...snapshot, contextEpoch: "01" }],
    ["signed context epoch", { ...snapshot, contextEpoch: "+1" }],
    ["whitespace context epoch", { ...snapshot, contextEpoch: " 1" }],
    ["overflow context epoch", { ...snapshot, contextEpoch: "18446744073709551616" }],
    ["removed panel side", { ...snapshot, panelSide: "left" }],
    ["invalid mode", { ...snapshot, mode: "celebrating" }],
    ["invalid policy", { ...snapshot, renderPolicy: "hidden" }],
    ["invalid avatar", { ...snapshot, avatar: "robot" }],
    ["invalid scale", { ...snapshot, scale: "huge" }],
    ["invalid dancing", { ...snapshot, dancing: "yes" }],
    ["non-object", "ready"],
  ])("rejects a snapshot with %s", (_label, value) => {
    expect(parseCharacterSnapshot(value)).toBeNull();
  });

  it.each(events)("parses the $kind event", (value) => {
    expect(parseCharacterEvent(value)).toEqual({
      ...value,
      sequence: BigInt(value.sequence),
      contextEpoch: 7n,
    });
  });

  it.each([
    ["unknown key", { ...completedEvent, prompt: "secret" }],
    ["missing kind", without(completedEvent, "kind")],
    ["protocol v2", { ...completedEvent, protocolVersion: 2 }],
    ["bad sequence", { ...completedEvent, sequence: "1.0" }],
    ["noncanonical sequence", { ...completedEvent, sequence: "01" }],
    ["overflow sequence", { ...completedEvent, sequence: "18446744073709551616" }],
    ["missing context epoch", without(completedEvent, "contextEpoch")],
    ["noncanonical context epoch", { ...completedEvent, contextEpoch: "01" }],
    ["signed context epoch", { ...completedEvent, contextEpoch: "+1" }],
    ["whitespace context epoch", { ...completedEvent, contextEpoch: " 1" }],
    ["overflow context epoch", { ...completedEvent, contextEpoch: "18446744073709551616" }],
    ["removed importance", { ...completedEvent, importance: "normal" }],
    ["removed completion", { ...completedEvent, completion: "standard" }],
    ["removed dance", { ...exceptionalEvent, dance: "arms" }],
    ["unknown kind", { ...completedEvent, kind: "celebration" }],
  ])("rejects an event with %s", (_label, value) => {
    expect(parseCharacterEvent(value)).toBeNull();
  });

  it("accepts null or a finite normalized pointer", () => {
    expect(parsePointer(null)).toBeNull();
    expect(parsePointer({ x: 0, y: 1 })).toEqual({ x: 0, y: 1 });
    expect(parsePointer({ x: 0.25, y: 0.75 })).toEqual({ x: 0.25, y: 0.75 });
  });

  it.each([
    { x: -0.01, y: 0.5 },
    { x: 0.5, y: 1.01 },
    { x: Number.NaN, y: 0.5 },
    { x: 0.5, y: Number.POSITIVE_INFINITY },
    { x: 0.5, y: 0.5, task: "secret" },
    { x: "0.5", y: 0.5 },
  ])("rejects malformed pointer $x,$y", (value) => {
    expect(parsePointer(value)).toBeUndefined();
  });
});

function without<T extends Record<string, unknown>, K extends keyof T>(
  value: T,
  key: K,
): Omit<T, K> {
  const copy = { ...value };
  delete copy[key];
  return copy;
}
