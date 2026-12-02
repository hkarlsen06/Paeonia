import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { newTest } from "../test.setup";
import { LIMITS, rateLimiter, tokenBuckets, type RateLimitName } from "./rateLimits";

// Drives @convex-dev/rate-limiter and `tokenBuckets` with the same seeded random sequences of
// (time step, key, count, check or limit, shard picks) and asserts identical answers.
const SEEDS = Number(process.env.PARITY_SEEDS ?? 2);
const STEPS = Number(process.env.PARITY_STEPS ?? 300);

function mulberry32(seed: number) {
  return () => {
    seed = (seed + 0x6d2b79f5) | 0;
    let t = Math.imul(seed ^ (seed >>> 15), 1 | seed);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

let picks: number[] = [];
beforeEach(() => {
  vi.useFakeTimers({ toFake: ["Date"] });
  vi.spyOn(Math, "random").mockImplementation(() => {
    const next = picks.shift();
    if (next === undefined) throw new Error("unexpected Math.random call");
    return next;
  });
});
afterEach(() => {
  vi.restoreAllMocks();
  vi.useRealTimers();
});

type Outcome = { ok?: boolean; retryAfter?: number; error?: string };

test.each(Object.keys(LIMITS) as RateLimitName[])("%s answers like the component", async (name) => {
  const bucket: { rate: number; period: number; capacity?: number; shards?: number } = LIMITS[name];
  const shards = bucket.shards ?? 1;
  const capacity = bucket.capacity ?? bucket.rate;
  const maxCount = capacity / (shards < 3 ? 1 : shards / 2);
  const tokenMs = bucket.period / bucket.rate;
  const seen = { ok: 0, refused: 0, thrown: 0, sharedOk: 0, checks: 0 };

  for (let seed = 1; seed <= SEEDS; seed++) {
    const rng = mulberry32(seed * 7919 + name.length);
    const t = newTest();
    let now = Date.parse("2026-10-10T12:00:00.000Z");
    for (let step = 0; step < STEPS; step++) {
      const r = rng();
      now += r < 0.35 ? 0 : r < 0.85 ? Math.floor(rng() * tokenMs * maxCount * 0.3) : r < 0.97 ? Math.floor(rng() * bucket.period) : 2 * bucket.period;
      vi.setSystemTime(now);
      const key = [undefined, "a", "b"][Math.floor(rng() * 3)];
      const c = rng();
      const count =
        c < 0.4 ? 1 : c < 0.43 ? 0 : c < 0.75 ? 1 + Math.floor(rng() * maxCount) : c < 0.85 ? Math.floor(maxCount) : c < 0.95 ? rng() * maxCount : maxCount + 1;
      const kind = rng() < 0.2 ? "check" : "limit";
      const shardPicks = [rng(), rng()];
      const args = { key, count };

      const [theirs, mine] = await t.run(async (ctx) => {
        const run = async (call: () => Promise<{ ok: boolean; retryAfter?: number }>): Promise<Outcome & { left: number }> => {
          picks = [...shardPicks];
          try {
            const { ok, retryAfter } = await call();
            return { ok, retryAfter, left: picks.length };
          } catch (error) {
            return { error: (error as Error).message.match(/Rate limit .*/)?.[0] ?? String(error), left: picks.length };
          }
        };
        return [
          await run(() => (kind === "check" ? rateLimiter.check(ctx, name, args) : rateLimiter.limit(ctx, name, args))),
          await run(() => (kind === "check" ? tokenBuckets.check(ctx, name, args) : tokenBuckets.limit(ctx, name, args))),
        ];
      });
      expect(mine, `${name} seed ${seed} step ${step} ${kind} ${JSON.stringify(args)}`).toEqual(theirs);
      if (theirs.error) seen.thrown++;
      else if (theirs.ok) seen.ok++;
      else seen.refused++;
      if (kind === "check") seen.checks++;
      if (theirs.ok && shards >= 3 && count > capacity / shards) seen.sharedOk++;
    }
  }
  expect(seen.ok).toBeGreaterThan(0);
  expect(seen.refused).toBeGreaterThan(0);
  expect(seen.thrown).toBeGreaterThan(0);
  if (shards >= 3) expect(seen.sharedOk).toBeGreaterThan(0);
  if (process.env.PARITY_REPORT) console.info(`PARITY ${name} ${JSON.stringify(seen)}`);
});
