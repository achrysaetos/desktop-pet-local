import { describe, expect, it } from "vitest";

import { AmbientScheduler, type AmbientClock } from "./ambientScheduler";

describe("AmbientScheduler", () => {
  it("uses the exact blink phase timing and schedules blinks 4-8 seconds apart", () => {
    const clock = fakeClock();
    const scheduler = new AmbientScheduler(clock, () => 0);

    expect(scheduler.tick()).toMatchObject({ blinkWeight: 0 });
    clock.now = 4_045;
    expect(scheduler.tick().blinkWeight).toBeCloseTo(0.5);
    clock.now = 4_090;
    expect(scheduler.tick().blinkWeight).toBe(1);
    clock.now = 4_120;
    expect(scheduler.tick().blinkWeight).toBe(1);
    clock.now = 4_180;
    expect(scheduler.tick().blinkWeight).toBeCloseTo(0.5);
    clock.now = 4_240;
    expect(scheduler.tick().blinkWeight).toBe(0);
    clock.now = 8_239;
    expect(scheduler.tick().blinkWeight).toBe(0);
    clock.now = 8_285;
    expect(scheduler.tick().blinkWeight).toBeCloseTo(0.5);
  });

  it("looks away every 8-16 seconds for 1-2 seconds", () => {
    const clock = fakeClock();
    const scheduler = new AmbientScheduler(clock, () => 0);

    clock.now = 7_999;
    expect(scheduler.tick().unattendedGaze).toBeNull();
    clock.now = 8_000;
    expect(scheduler.tick().unattendedGaze).toEqual({ x: 0, y: 0 });
    clock.now = 8_999;
    expect(scheduler.tick().unattendedGaze).toEqual({ x: 0, y: 0 });
    clock.now = 9_000;
    expect(scheduler.tick().unattendedGaze).toBeNull();
    clock.now = 16_999;
    expect(scheduler.tick().unattendedGaze).toBeNull();
    clock.now = 17_000;
    expect(scheduler.tick().unattendedGaze).toEqual({ x: 0, y: 0 });
  });

  it("keeps restrained blinking but disables unattended gaze under reduced motion", () => {
    const clock = fakeClock();
    const scheduler = new AmbientScheduler(clock, () => 0);
    scheduler.configure({ reducedMotion: true, speaking: false });

    clock.now = 4_090;
    expect(scheduler.tick().blinkWeight).toBe(1);
    clock.now = 8_000;
    expect(scheduler.tick().unattendedGaze).toBeNull();
  });

  it("emits bounded speech vowel pulses only while speaking", () => {
    const clock = fakeClock();
    const scheduler = new AmbientScheduler(clock, () => 0.5);

    expect(scheduler.tick().vowelWeight).toBe(0);
    scheduler.configure({ reducedMotion: false, speaking: true });
    expect(scheduler.tick().vowelWeight).toBeCloseTo(0.225);
    scheduler.configure({ reducedMotion: false, speaking: false });
    expect(scheduler.tick().vowelWeight).toBe(0);
  });

  it("resets active phases to neutral and reschedules from the current clock", () => {
    const clock = fakeClock();
    const scheduler = new AmbientScheduler(clock, () => 0);

    clock.now = 8_050;
    expect(scheduler.tick()).toMatchObject({
      blinkWeight: 0,
      unattendedGaze: { x: 0, y: 0 },
    });

    scheduler.reset();
    expect(scheduler.tick()).toMatchObject({
      blinkWeight: 0,
      unattendedGaze: null,
    });
    clock.now = 12_049;
    expect(scheduler.tick().blinkWeight).toBe(0);
    clock.now = 12_095;
    expect(scheduler.tick().blinkWeight).toBeCloseTo(0.5);
    clock.now = 16_049;
    expect(scheduler.tick().unattendedGaze).toBeNull();
    clock.now = 16_050;
    expect(scheduler.tick().unattendedGaze).toEqual({ x: 0, y: 0 });
  });

  it("stops all ambient output after disposal", () => {
    const clock = fakeClock();
    const scheduler = new AmbientScheduler(clock, () => 0);
    scheduler.dispose();
    clock.now = 8_100;

    expect(scheduler.tick()).toEqual({
      blinkWeight: 0,
      unattendedGaze: null,
      vowelWeight: 0,
    });
  });
});

function fakeClock(): AmbientClock & { now: number } {
  return {
    now: 0,
    nowMilliseconds() {
      return this.now;
    },
  };
}
