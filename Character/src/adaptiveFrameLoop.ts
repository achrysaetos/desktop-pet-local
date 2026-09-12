import type { CharacterScale, RenderPolicy } from "./protocol";

export interface FrameClock {
  nowMilliseconds(): number;
}

export interface FrameScheduler {
  request(callback: FrameRequestCallback): number;
  cancel(id: number): void;
}

export interface AdaptiveFrameLoopOptions {
  clock: FrameClock;
  scheduler: FrameScheduler;
  hasContinuousActivity?: () => boolean;
  onFrame(delta: number): void;
  onResume(): void;
}

const MAX_DELTA_SECONDS = 0.1;
const INTERACTION_BOOST_MILLISECONDS = 1_000;

export class AdaptiveFrameLoop {
  private policy: RenderPolicy = "suspended";
  private visible = true;
  private contextLost = false;
  private paused = false;
  private boostedUntil = Number.NEGATIVE_INFINITY;
  private lastFrameAt: number | null = null;
  private frameId: number | null = null;
  private running = false;
  private disposed = false;

  public constructor(private readonly options: AdaptiveFrameLoopOptions) {}

  public get currentFramesPerSecond(): number {
    if (
      this.disposed ||
      this.paused ||
      this.contextLost ||
      !this.visible ||
      this.policy === "suspended"
    ) {
      return 0;
    }
    if (this.options.clock.nowMilliseconds() < this.boostedUntil) {
      return 60;
    }
    if (this.options.hasContinuousActivity?.() === true) {
      return 30;
    }
    return this.policy === "active" ? 30 : 15;
  }

  public setPolicy(policy: RenderPolicy): void {
    this.policy = policy;
    this.refresh();
  }

  public setVisible(visible: boolean): void {
    this.visible = visible;
    this.refresh();
  }

  public setContextLost(contextLost: boolean): void {
    this.contextLost = contextLost;
    this.refresh();
  }

  public setPaused(paused: boolean): void {
    this.paused = paused;
    this.refresh();
  }

  public noteActivity(): void {
    if (this.disposed) {
      return;
    }
    this.boostedUntil = this.options.clock.nowMilliseconds()
      + INTERACTION_BOOST_MILLISECONDS;
    this.refresh();
  }

  public dispose(): void {
    if (this.disposed) {
      return;
    }
    this.disposed = true;
    this.stop();
  }

  private readonly handleFrame: FrameRequestCallback = (timestamp) => {
    this.frameId = null;
    if (!this.running || this.currentFramesPerSecond === 0) {
      this.refresh();
      return;
    }

    const previous = this.lastFrameAt;
    const interval = 1_000 / this.currentFramesPerSecond;
    if (previous === null) {
      this.lastFrameAt = timestamp;
      this.options.onFrame(0);
    } else if (timestamp - previous >= interval - 0.5) {
      const delta = Math.min(
        Math.max(0, timestamp - previous) / 1_000,
        MAX_DELTA_SECONDS,
      );
      this.lastFrameAt = timestamp;
      this.options.onFrame(delta);
    }
    this.schedule();
  };

  private refresh(): void {
    const shouldRun = this.currentFramesPerSecond > 0;
    if (shouldRun && !this.running) {
      this.running = true;
      this.lastFrameAt = null;
      this.options.onResume();
      this.schedule();
    } else if (!shouldRun && this.running) {
      this.stop();
    }
  }

  private schedule(): void {
    if (this.running && this.frameId === null) {
      this.frameId = this.options.scheduler.request(this.handleFrame);
    }
  }

  private stop(): void {
    this.running = false;
    this.lastFrameAt = null;
    if (this.frameId !== null) {
      this.options.scheduler.cancel(this.frameId);
      this.frameId = null;
    }
  }
}

export function pixelRatioCapFor(
  scale: CharacterScale,
  devicePixelRatio: number,
): number {
  const cap = scale === "small" ? 1.5 : scale === "medium" ? 1.75 : 2;
  const ratio = Number.isFinite(devicePixelRatio) && devicePixelRatio > 0
    ? devicePixelRatio
    : 1;
  return Math.min(ratio, cap);
}

export const BROWSER_FRAME_SCHEDULER: FrameScheduler = {
  request: (callback) => window.requestAnimationFrame(callback),
  cancel: (id) => window.cancelAnimationFrame(id),
};
