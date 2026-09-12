import type { NormalizedPointer } from "./protocol";

export interface AmbientClock {
  nowMilliseconds(): number;
}

export interface AmbientFrame {
  blinkWeight: number;
  unattendedGaze: NormalizedPointer | null;
  vowelWeight: number;
}

export interface AmbientConfiguration {
  reducedMotion: boolean;
  speaking: boolean;
}

export class AmbientScheduler {
  private configuration: AmbientConfiguration = {
    reducedMotion: false,
    speaking: false,
  };
  private nextBlinkAt: number;
  private nextGazeAt: number;
  private gaze: { target: NormalizedPointer; endsAt: number } | null = null;
  private disposed = false;

  public constructor(
    private readonly clock: AmbientClock,
    private readonly random: () => number,
  ) {
    const now = this.clock.nowMilliseconds();
    this.nextBlinkAt = now + this.randomRange(4_000, 8_000);
    this.nextGazeAt = now + this.randomRange(8_000, 16_000);
  }

  public configure(configuration: AmbientConfiguration): void {
    this.configuration = { ...configuration };
    if (configuration.reducedMotion) {
      this.gaze = null;
    }
  }

  public tick(): AmbientFrame {
    if (this.disposed) {
      return EMPTY_FRAME;
    }

    const now = this.clock.nowMilliseconds();
    const blinkWeight = this.blinkWeight(now);
    const unattendedGaze = this.gazeTarget(now);
    const vowelWeight = this.configuration.speaking
      ? this.randomRange(0.15, 0.3)
      : 0;
    return { blinkWeight, unattendedGaze, vowelWeight };
  }

  public reset(): void {
    if (this.disposed) {
      return;
    }
    const now = this.clock.nowMilliseconds();
    this.gaze = null;
    this.nextBlinkAt = now + this.randomRange(4_000, 8_000);
    this.nextGazeAt = now + this.randomRange(8_000, 16_000);
  }

  public dispose(): void {
    this.disposed = true;
    this.gaze = null;
  }

  private blinkWeight(now: number): number {
    const elapsed = now - this.nextBlinkAt;
    if (elapsed < 0) {
      return 0;
    }
    if (elapsed < 90) {
      return elapsed / 90;
    }
    if (elapsed < 120) {
      return 1;
    }
    if (elapsed < 240) {
      return 1 - (elapsed - 120) / 120;
    }

    this.nextBlinkAt = now + this.randomRange(4_000, 8_000);
    return 0;
  }

  private gazeTarget(now: number): NormalizedPointer | null {
    if (this.configuration.reducedMotion) {
      if (now >= this.nextGazeAt) {
        this.nextGazeAt = now + this.randomRange(8_000, 16_000);
      }
      return null;
    }

    if (this.gaze !== null) {
      if (now < this.gaze.endsAt) {
        return this.gaze.target;
      }
      this.gaze = null;
      this.nextGazeAt = now + this.randomRange(8_000, 16_000);
      return null;
    }

    if (now < this.nextGazeAt) {
      return null;
    }
    const target = { x: this.randomUnit(), y: this.randomUnit() };
    this.gaze = {
      target,
      endsAt: now + this.randomRange(1_000, 2_000),
    };
    return target;
  }

  private randomRange(minimum: number, maximum: number): number {
    return minimum + (maximum - minimum) * this.randomUnit();
  }

  private randomUnit(): number {
    return Math.min(1, Math.max(0, this.random()));
  }
}

const EMPTY_FRAME: AmbientFrame = {
  blinkWeight: 0,
  unattendedGaze: null,
  vowelWeight: 0,
};
