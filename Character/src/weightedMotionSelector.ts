import type { OneShotMotionId } from "./catalog";
import type { WeightedMotion } from "./behaviorPolicy";

export function selectWeightedMotion(
  pool: readonly WeightedMotion[],
  lastStarted: OneShotMotionId | null,
  random: () => number,
): OneShotMotionId {
  if (pool.length === 0 || pool.some(({ weight }) => !Number.isFinite(weight) || weight <= 0)) {
    throw new Error("Motion pool must contain positive finite weights");
  }
  const alternatives = pool.length >= 3 && lastStarted !== null
    ? pool.filter(({ motion }) => motion !== lastStarted)
    : [];
  const candidates = alternatives.length > 0 ? alternatives : pool;
  const sample = random();
  if (!Number.isFinite(sample) || sample < 0 || sample >= 1) {
    throw new Error("Weighted selector random value must be in [0, 1)");
  }
  const total = candidates.reduce((sum, { weight }) => sum + weight, 0);
  let cursor = sample * total;
  for (const candidate of candidates) {
    if (cursor < candidate.weight) return candidate.motion;
    cursor -= candidate.weight;
  }
  return candidates[candidates.length - 1]!.motion;
}
