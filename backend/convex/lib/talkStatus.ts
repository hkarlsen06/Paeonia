import { findCurrentCouple } from "./access";
import type { ReaderCtx } from "./db";
import { findMemberStatus } from "./memberStatus";

// The notification service can see when to resume audible alerts, never the status itself or
// whether it came from a Focus.

/** The longest busy time a phone can set with an end. Until 07:00 is at most a day away. */
export const MAX_BUSY_MS = 26 * 3_600_000;

/** Whether the person is busy at `now`. Alerts to them that may break through go out passive then. */
export async function isBusyNow(ctx: ReaderCtx, userId: string, now: string): Promise<boolean> {
  const couple = await findCurrentCouple(ctx, userId);
  if (!couple) return false;
  const status = (await findMemberStatus(ctx, couple.id, userId))?.sealed_talk;
  return status !== undefined && status.quiet_through > now;
}
