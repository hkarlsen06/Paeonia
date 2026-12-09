import type { Doc } from "../_generated/dataModel";
import type { ReaderCtx } from "./db";

// Free to talk or busy (`memberStatus:set_talk_status`, docs/features/calling.md). A person is busy
// while `profiles.talk_status.busy` is set and its `busy_until` has not passed.

/** The longest busy time a phone can set with an end. Until 07:00 is at most a day away. */
export const MAX_BUSY_MS = 26 * 3_600_000;

type TalkStatus = Doc<"profiles">["talk_status"];

/** Free or busy as the app reads it. `busy_until` is null while busy until turned off. */
export function talkStatusView(status: TalkStatus) {
  return status?.busy !== true
    ? { busy: false, busy_until: null, source: null }
    : { busy: true, busy_until: status.busy_until ?? null, source: status.source };
}

/** Whether the person is busy at `now`. Alerts to them that may break through go out passive then. */
export async function isBusyNow(ctx: ReaderCtx, userId: string, now: string): Promise<boolean> {
  const profile = await ctx.db
    .query("profiles")
    .withIndex("by_user_id", (q) => q.eq("user_id", userId))
    .unique();
  const status = profile?.talk_status;
  return status?.busy === true && (status.busy_until === undefined || status.busy_until > now);
}
