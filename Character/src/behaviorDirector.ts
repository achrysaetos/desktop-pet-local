import type { AmbientFrame } from "./ambientScheduler";
import type { OneShotLifecycle } from "./animationController";
import {
  MOTION_POOLS,
  SEMANTIC_EVENT_POOL,
  semanticPriority,
  type MotionPoolId,
  type WeightedMotion,
} from "./behaviorPolicy";
import {
  danceMotionsForAvatar,
  type AvatarId,
  type OneShotMotionId,
} from "./catalog";
import type {
  CharacterEvent,
  CharacterSnapshot,
  NormalizedPointer,
} from "./protocol";
import { selectWeightedMotion } from "./weightedMotionSelector";

export type BehaviorExpression =
  | "subdued"
  | "searching"
  | "neutral"
  | "focused"
  | "surprised"
  | "sad";
export type BehaviorGaze = "ambient" | "user" | "focused" | "searching";

export interface PersistentBehavior {
  expression: BehaviorExpression;
  expressionWeight: number;
  gaze: BehaviorGaze;
  speaking: boolean;
}

export interface BehaviorReaction {
  motion: OneShotMotionId;
}

export interface ProceduralBehavior extends AmbientFrame {
  pointer: NormalizedPointer | null;
}

export interface BehaviorSink {
  applyPersistent(behavior: PersistentBehavior): void;
  applyProcedural(behavior: ProceduralBehavior): void;
  playReaction(
    reaction: BehaviorReaction,
    lifecycle: OneShotLifecycle,
  ): boolean;
  cancelReaction(): void;
}

export interface BehaviorClock {
  nowMilliseconds(): number;
}

export interface BehaviorDirectorOptions {
  clock: BehaviorClock;
  random: () => number;
}

type ReactionClass = "ambient" | "semantic" | "dance";

interface ActiveReaction {
  generation: number;
  class: ReactionClass;
  pool: MotionPoolId | null;
  event: CharacterEvent | null;
  motion: OneShotMotionId;
}

type SemanticReactionKind = keyof typeof SEMANTIC_EVENT_POOL;
type SemanticReactionEvent = CharacterEvent & { kind: SemanticReactionKind };

interface PendingSemantic {
  event: SemanticReactionEvent;
  priority: number;
}

export class BehaviorDirector {
  private snapshot: CharacterSnapshot | null = null;
  private active: ActiveReaction | null = null;
  private pending: PendingSemantic | null = null;
  private generation = 0;
  private readonly lastStartedByPool = new Map<MotionPoolId, OneShotMotionId>();
  private readonly lastStartedDanceByAvatar =
    new Map<AvatarId, OneShotMotionId>();
  private pointerTarget: NormalizedPointer | null = null;
  private pointerGreetingAvailableAt = 0;
  private restlessnessEligibleSince: number | null = null;
  private restlessnessDeadline: number | null = null;
  private longWorkStartedAt: number | null = null;
  private longWorkConsumedEpoch: bigint | null = null;
  private easedPointer: NormalizedPointer = { x: 0.5, y: 0.5 };
  private allowsProceduralGaze = true;
  private disposed = false;

  public constructor(
    private readonly sink: BehaviorSink,
    private readonly options: BehaviorDirectorOptions,
  ) {}

  public get hasActiveReaction(): boolean {
    return this.active !== null;
  }

  public setSnapshot(snapshot: CharacterSnapshot): boolean {
    if (
      this.disposed ||
      (this.snapshot !== null && snapshot.revision <= this.snapshot.revision)
    ) {
      return false;
    }

    this.applySnapshot(snapshot, false);
    return true;
  }

  public replaySnapshot(snapshot: CharacterSnapshot): boolean {
    if (
      this.disposed ||
      this.snapshot === null ||
      snapshot.revision !== this.snapshot.revision
    ) {
      return false;
    }
    this.applySnapshot(snapshot, true);
    return true;
  }

  public dispatchEvent(event: CharacterEvent): boolean {
    if (this.disposed || this.snapshot === null) {
      return false;
    }
    if (
      event.contextEpoch !== this.snapshot.contextEpoch ||
      this.snapshot.reducedMotion ||
      this.snapshot.renderPolicy === "suspended"
    ) {
      return true;
    }

    if (event.kind === "turnInterrupted") {
      this.pending = null;
      this.cancelActiveReaction();
      this.reconcileContinuousDance();
      return true;
    }

    const pool = SEMANTIC_EVENT_POOL[event.kind];
    if (MOTION_POOLS[pool].length === 0) {
      return true;
    }

    const pending: PendingSemantic = {
      event: { ...event, kind: event.kind },
      priority: semanticPriority(event.kind),
    };
    if (this.active === null) {
      this.startSemantic(pending);
    } else if (this.active.class === "semantic") {
      if (this.pending === null || pending.priority >= this.pending.priority) {
        this.pending = pending;
      }
    } else {
      this.cancelActiveReaction();
      this.startSemantic(pending);
    }
    return true;
  }

  public setPointer(pointer: NormalizedPointer | null): void {
    if (this.disposed) {
      return;
    }
    const previous = this.pointerTarget;
    this.pointerTarget = pointer;
    const now = this.options.clock.nowMilliseconds();
    this.reconcileRestlessness(now);
    if (previous === null && pointer !== null) {
      this.tryStartAmbient("pointerEntry");
    }
  }

  public tick(delta: number, ambient: AmbientFrame): void {
    if (this.disposed) {
      return;
    }

    const now = this.options.clock.nowMilliseconds();
    this.evaluateRestlessness(now);
    this.evaluateLongWork(now);

    const reducedMotion = this.snapshot?.reducedMotion ?? false;
    let pointer: NormalizedPointer | null = null;
    if (
      this.allowsProceduralGaze &&
      !reducedMotion &&
      this.pointerTarget !== null
    ) {
      const factor = pointerEasingFactor(delta);
      this.easedPointer = {
        x: this.easedPointer.x + (this.pointerTarget.x - this.easedPointer.x) * factor,
        y: this.easedPointer.y + (this.pointerTarget.y - this.easedPointer.y) * factor,
      };
      pointer = { ...this.easedPointer };
    }

    this.sink.applyProcedural({
      blinkWeight: ambient.blinkWeight,
      unattendedGaze: reducedMotion || !this.allowsProceduralGaze
        ? null
        : ambient.unattendedGaze,
      vowelWeight: ambient.vowelWeight,
      pointer,
    });
  }

  public dispose(): void {
    if (this.disposed) {
      return;
    }
    this.disposed = true;
    this.pending = null;
    this.cancelActiveReaction();
  }

  private applySnapshot(
    snapshot: CharacterSnapshot,
    forcePersistent: boolean,
  ): void {
    const previous = this.snapshot;
    const epochChanged = previous !== null &&
      previous.contextEpoch !== snapshot.contextEpoch;
    const persistent = persistentBehavior(snapshot);
    const behaviorChanged = forcePersistent || previous === null ||
      !samePersistentBehavior(persistentBehavior(previous), persistent);
    const invalidatesReaction = previous !== null && (
      forcePersistent ||
      previous.contextEpoch !== snapshot.contextEpoch ||
      previous.avatar !== snapshot.avatar ||
      (!previous.reducedMotion && snapshot.reducedMotion)
    );

    this.snapshot = snapshot;
    if (epochChanged) {
      this.restlessnessEligibleSince = null;
      this.restlessnessDeadline = null;
      this.longWorkStartedAt = null;
      this.longWorkConsumedEpoch = null;
    }
    if (invalidatesReaction) {
      this.pending = null;
      this.cancelActiveReaction();
    } else if (
      snapshot.renderPolicy === "suspended" &&
      previous?.renderPolicy !== "suspended"
    ) {
      this.pending = null;
    }
    if (!snapshot.dancing && this.active?.class === "dance") {
      this.cancelActiveReaction();
    }

    this.allowsProceduralGaze = persistent.gaze === "ambient";
    if (behaviorChanged) {
      this.sink.applyPersistent(persistent);
    }
    this.reconcileContinuousDance();
    const now = this.options.clock.nowMilliseconds();
    this.reconcileRestlessness(now);
    this.reconcileLongWork(now);
  }

  private startSemantic(pending: PendingSemantic): void {
    if (!this.isStillValid(pending.event)) {
      this.reconcileContinuousDance();
      return;
    }
    const pool = SEMANTIC_EVENT_POOL[pending.event.kind];
    const motion = selectWeightedMotion(
      MOTION_POOLS[pool],
      this.lastStartedByPool.get(pool) ?? null,
      this.options.random,
    );
    this.startReaction("semantic", pool, pending.event, motion);
  }

  private tryStartAmbient(pool: "pointerEntry" | "restlessness" | "longWork"): void {
    if (
      this.active !== null ||
      this.pending !== null ||
      !this.isAmbientPolicyEligible()
    ) {
      return;
    }
    if (
      (pool === "pointerEntry" && (
        this.snapshot?.mode !== "ready" ||
        this.options.clock.nowMilliseconds() < this.pointerGreetingAvailableAt
      )) ||
      (pool === "restlessness" && !this.isRestlessnessEligible()) ||
      (pool === "longWork" && !this.isSilentWorking())
    ) {
      return;
    }

    const motion = selectWeightedMotion(
      MOTION_POOLS[pool],
      this.lastStartedByPool.get(pool) ?? null,
      this.options.random,
    );
    this.startReaction("ambient", pool, null, motion);
  }

  private startReaction(
    reactionClass: ReactionClass,
    pool: MotionPoolId | null,
    event: CharacterEvent | null,
    motion: OneShotMotionId,
  ): void {
    this.restlessnessEligibleSince = null;
    this.restlessnessDeadline = null;
    const generation = ++this.generation;
    this.active = {
      generation,
      class: reactionClass,
      pool,
      event,
      motion,
    };
    const accepted = this.sink.playReaction(
      { motion },
      {
        started: () => {
          if (this.active?.generation !== generation) {
            return;
          }
          if (pool !== null) {
            this.lastStartedByPool.set(pool, motion);
            if (pool === "pointerEntry") {
              this.pointerGreetingAvailableAt =
                this.options.clock.nowMilliseconds() + 120_000;
            }
          } else if (reactionClass === "dance" && this.snapshot !== null) {
            this.lastStartedDanceByAvatar.set(this.snapshot.avatar, motion);
          }
        },
        completed: () => this.settleReaction(generation),
        cancelled: () => this.settleReaction(generation),
      },
    );
    if (!accepted && this.active?.generation === generation) {
      this.active = null;
      if (reactionClass === "semantic") {
        this.reconcileContinuousDance();
      }
    }
  }

  private settleReaction(generation: number): void {
    if (this.disposed || this.active?.generation !== generation) {
      return;
    }
    this.active = null;

    const pending = this.pending;
    this.pending = null;
    if (pending !== null && this.isStillValid(pending.event)) {
      this.startSemantic(pending);
    } else {
      this.reconcileContinuousDance();
    }
  }

  private evaluateRestlessness(now: number): void {
    this.reconcileRestlessness(now);
    if (this.restlessnessEligibleSince === null) {
      return;
    }
    this.restlessnessDeadline ??= this.restlessnessEligibleSince + 240_000 +
      120_000 * this.options.random();
    if (now < this.restlessnessDeadline) {
      return;
    }

    this.restlessnessEligibleSince = null;
    this.restlessnessDeadline = null;
    this.tryStartAmbient("restlessness");
  }

  private reconcileRestlessness(now: number): void {
    if (!this.isRestlessnessEligible()) {
      this.restlessnessEligibleSince = null;
      this.restlessnessDeadline = null;
      return;
    }
    this.restlessnessEligibleSince ??= now;
  }

  private evaluateLongWork(now: number): void {
    this.reconcileLongWork(now);
    if (
      this.snapshot === null ||
      this.longWorkStartedAt === null ||
      this.longWorkConsumedEpoch === this.snapshot.contextEpoch ||
      now - this.longWorkStartedAt < 25_000
    ) {
      return;
    }

    this.longWorkConsumedEpoch = this.snapshot.contextEpoch;
    this.longWorkStartedAt = null;
    this.tryStartAmbient("longWork");
  }

  private reconcileLongWork(now: number): void {
    if (!this.isSilentWorking()) {
      this.longWorkStartedAt = null;
      return;
    }
    if (this.longWorkConsumedEpoch !== this.snapshot?.contextEpoch) {
      this.longWorkStartedAt ??= now;
    }
  }

  private isRestlessnessEligible(): boolean {
    return this.isAmbientPolicyEligible() &&
      this.snapshot?.mode === "ready" &&
      this.pointerTarget === null &&
      this.active === null &&
      this.pending === null;
  }

  private isSilentWorking(): boolean {
    return this.isAmbientPolicyEligible() &&
      this.snapshot?.mode === "working" &&
      !this.snapshot.isStreaming;
  }

  private isAmbientPolicyEligible(): boolean {
    return this.snapshot !== null &&
      !this.snapshot.reducedMotion &&
      !this.snapshot.dancing &&
      this.snapshot.renderPolicy !== "suspended";
  }

  private isStillValid(event: CharacterEvent): boolean {
    return this.snapshot !== null &&
      event.contextEpoch === this.snapshot.contextEpoch &&
      !this.snapshot.reducedMotion &&
      this.snapshot.renderPolicy !== "suspended";
  }

  private reconcileContinuousDance(): void {
    if (
      this.snapshot?.dancing !== true ||
      this.snapshot.reducedMotion ||
      this.snapshot.renderPolicy === "suspended" ||
      this.active !== null ||
      this.pending !== null
    ) {
      return;
    }

    const avatar = this.snapshot.avatar;
    const pool: readonly WeightedMotion[] = danceMotionsForAvatar(avatar)
      .map(({ id }) => ({ motion: id, weight: 1 }));
    const lastStarted = this.lastStartedDanceByAvatar.get(avatar);
    const candidates = lastStarted !== undefined && pool.length > 1
      ? pool.filter(({ motion }) => motion !== lastStarted)
      : pool;
    const motion = selectWeightedMotion(candidates, null, this.options.random);
    this.startReaction("dance", null, null, motion);
  }

  private cancelActiveReaction(): void {
    if (this.active === null) {
      return;
    }
    this.generation += 1;
    this.active = null;
    this.sink.cancelReaction();
  }
}

function samePersistentBehavior(
  before: PersistentBehavior,
  after: PersistentBehavior,
): boolean {
  return before.expression === after.expression &&
    before.expressionWeight === after.expressionWeight &&
    before.gaze === after.gaze &&
    before.speaking === after.speaking;
}

export function pointerEasingFactor(delta: number): number {
  return 1 - Math.exp(-8 * Math.max(0, delta));
}

function persistentBehavior(snapshot: CharacterSnapshot): PersistentBehavior {
  let expression: BehaviorExpression = "neutral";
  let gaze: BehaviorGaze = "ambient";
  let expressionWeight = 1;

  switch (snapshot.mode) {
    case "offline":
      expression = "subdued";
      break;
    case "connecting":
      expression = "searching";
      gaze = "searching";
      break;
    case "needsFolder":
      gaze = "user";
      break;
    case "working":
      expression = "focused";
      gaze = "focused";
      break;
    case "needsApproval":
    case "needsAttention":
    case "needsInput":
      expression = "surprised";
      gaze = "user";
      break;
    case "error":
      expression = "sad";
      expressionWeight = 0.35;
      break;
    case "ready":
    case "unknown":
      break;
  }

  return {
    expression,
    expressionWeight,
    gaze,
    speaking: snapshot.isStreaming,
  };
}
