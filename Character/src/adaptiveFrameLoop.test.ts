import { describe, expect, it, vi } from "vitest";

import {
  AdaptiveFrameLoop,
  pixelRatioCapFor,
  type FrameScheduler,
} from "./adaptiveFrameLoop";

describe("AdaptiveFrameLoop", () => {
  it("selects 60 FPS for one second, then 30 active or 15 idle", () => {
    const harness = createHarness();
    harness.loop.setPolicy("active");
    harness.loop.noteActivity();

    expect(harness.loop.currentFramesPerSecond).toBe(60);
    harness.clock.now = 999;
    expect(harness.loop.currentFramesPerSecond).toBe(60);
    harness.clock.now = 1_000;
    expect(harness.loop.currentFramesPerSecond).toBe(30);
    harness.loop.setPolicy("idle");
    expect(harness.loop.currentFramesPerSecond).toBe(15);
  });

  it("holds 30 FPS for a whole reaction after the interaction burst", () => {
    const harness = createHarness();
    harness.loop.setPolicy("idle");
    harness.loop.noteActivity();
    harness.clock.now = 1_000;

    harness.continuous.active = true;
    expect(harness.loop.currentFramesPerSecond).toBe(30);
    harness.loop.setVisible(false);
    expect(harness.loop.currentFramesPerSecond).toBe(0);
    harness.loop.setVisible(true);
    harness.loop.setContextLost(true);
    expect(harness.loop.currentFramesPerSecond).toBe(0);
    harness.loop.setContextLost(false);
    harness.loop.setPaused(true);
    expect(harness.loop.currentFramesPerSecond).toBe(0);
    harness.loop.setPaused(false);
    harness.continuous.active = false;
    expect(harness.loop.currentFramesPerSecond).toBe(15);
  });

  it("renders zero FPS while suspended, context-lost, hidden, or paused", () => {
    const harness = createHarness();
    harness.loop.setPolicy("active");
    expect(harness.scheduler.pending).toBe(1);

    harness.loop.setPaused(true);
    expect(harness.loop.currentFramesPerSecond).toBe(0);
    expect(harness.scheduler.pending).toBe(0);
    harness.loop.setPaused(false);
    harness.loop.setContextLost(true);
    expect(harness.loop.currentFramesPerSecond).toBe(0);
    harness.loop.setContextLost(false);
    harness.loop.setVisible(false);
    expect(harness.loop.currentFramesPerSecond).toBe(0);
    harness.loop.setVisible(true);
    harness.loop.setPolicy("suspended");
    expect(harness.loop.currentFramesPerSecond).toBe(0);
  });

  it("caps delta at 0.1 seconds and resets timing when rendering resumes", () => {
    const harness = createHarness();
    harness.loop.setPolicy("active");
    harness.scheduler.fire(0);
    harness.scheduler.fire(1_000);
    expect(harness.frames).toEqual([0, 0.1]);

    harness.loop.setVisible(false);
    harness.clock.now = 5_000;
    harness.loop.setVisible(true);
    harness.scheduler.fire(5_000);

    expect(harness.frames).toEqual([0, 0.1, 0]);
    expect(harness.onResume).toHaveBeenCalledTimes(2);
  });

  it("uses the exact pixel-ratio caps for each scale", () => {
    expect(pixelRatioCapFor("small", 3)).toBe(1.5);
    expect(pixelRatioCapFor("medium", 3)).toBe(1.75);
    expect(pixelRatioCapFor("large", 3)).toBe(2);
    expect(pixelRatioCapFor("large", 1.25)).toBe(1.25);
  });
});

function createHarness() {
  const clock = { now: 0, nowMilliseconds: () => clock.now };
  const scheduler = new FakeFrameScheduler();
  const frames: number[] = [];
  const onResume = vi.fn();
  const continuous = { active: false };
  const loop = new AdaptiveFrameLoop({
    clock,
    scheduler,
    hasContinuousActivity: () => continuous.active,
    onFrame: (delta) => frames.push(delta),
    onResume,
  });
  scheduler.clock = clock;
  return { clock, continuous, frames, loop, onResume, scheduler };
}

class FakeFrameScheduler implements FrameScheduler {
  public clock!: { now: number };
  private nextId = 0;
  private callbacks = new Map<number, FrameRequestCallback>();

  public get pending(): number {
    return this.callbacks.size;
  }

  public request(callback: FrameRequestCallback): number {
    const id = ++this.nextId;
    this.callbacks.set(id, callback);
    return id;
  }

  public cancel(id: number): void {
    this.callbacks.delete(id);
  }

  public fire(time: number): void {
    this.clock.now = time;
    const entry = this.callbacks.entries().next().value as
      | [number, FrameRequestCallback]
      | undefined;
    if (entry === undefined) {
      throw new Error("No pending frame");
    }
    this.callbacks.delete(entry[0]);
    entry[1](time);
  }
}
