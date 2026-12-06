import type { Doc } from "../_generated/dataModel";
import { DATE_REMINDER_MINUTES, DATE_REMINDER_WINDOW_MINUTES } from "./dateReminders";
import type { WriterCtx } from "./db";
import { QUESTION_TIME_WINDOW_MINUTES } from "./questionTime";
import { resolveMemberStreakTimeZone } from "./streakDeadlines";
import { nextLocalTimeWindowStart } from "./time";

// The question time and date reminders each go out at a time of day on the person's own clock. So
// that their crons read only the people who are due, each person's settings row keeps when each
// window next starts, and the crons read an index range up to now. These inputs set it, and each
// place that changes one calls `scheduleDailyReminders`: the setting, the person's zone
// (`refreshStreakAfterDeviceTimeZoneChange` and `refreshStreakAfterProfileTimeZoneChange`), and
// joining a couple. Leaving a couple needs no call, because the next run finds no couple and
// clears it. A run that handled a person moves the reminder on to its next window.

type DailyReminder = {
  enabled: (preference: Doc<"notification_preferences">) => boolean;
  minutes: (preference: Doc<"notification_preferences">) => number;
  windowMinutes: number;
};

const DAILY_REMINDERS = {
  question_time_due_at: {
    enabled: (preference) => preference.question_time_enabled,
    minutes: (preference) => preference.question_time_minutes,
    windowMinutes: QUESTION_TIME_WINDOW_MINUTES,
  },
  date_reminders_due_at: {
    enabled: (preference) => preference.date_reminders_enabled,
    minutes: () => DATE_REMINDER_MINUTES,
    windowMinutes: DATE_REMINDER_WINDOW_MINUTES,
  },
} satisfies Record<string, DailyReminder>;

/** The `notification_preferences` field that holds when a daily reminder is next due. */
export type DailyReminderField = keyof typeof DAILY_REMINDERS;
const FIELDS = Object.keys(DAILY_REMINDERS) as DailyReminderField[];

/**
 * Stores when each of the person's daily reminders next starts, on their clock in the zone the
 * streak reminders use: today's window while it is not over at `now`, else tomorrow's. `handled`
 * is the reminder a run just dealt with at `now`, which moves on to its first start after `now`,
 * so the run never sees it again in the same window. A reminder that is off, or a person without
 * an active couple, has none.
 */
export async function scheduleDailyReminders(
  ctx: WriterCtx,
  userId: string,
  now: string,
  handled?: DailyReminderField,
): Promise<void> {
  const preference = await ctx.db
    .query("notification_preferences")
    .withIndex("by_user_id", (q) => q.eq("user_id", userId))
    .unique();
  if (!preference) return;
  const member = await ctx.db
    .query("couple_members")
    .withIndex("by_user_id_status_couple_id", (q) => q.eq("user_id", userId).eq("status", "active"))
    .first();
  let timeZone: string | null = null;
  const due: Record<DailyReminderField, string | undefined> = { question_time_due_at: undefined, date_reminders_due_at: undefined };
  for (const field of FIELDS) {
    const reminder: DailyReminder = DAILY_REMINDERS[field];
    if (member === null || !reminder.enabled(preference)) continue;
    timeZone ??= await resolveMemberStreakTimeZone(ctx, userId);
    const windowMinutes = field === handled ? 0 : reminder.windowMinutes;
    due[field] = new Date(
      nextLocalTimeWindowStart(Date.parse(now), timeZone, reminder.minutes(preference), windowMinutes),
    ).toISOString();
  }
  if (FIELDS.some((field) => preference[field] !== due[field])) await ctx.db.patch(preference._id, due);
}
