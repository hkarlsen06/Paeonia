import type { Doc } from "../_generated/dataModel";
import { addDaysToDate, localDateOf, localWallClockMs, zonedLocalToUtcMs } from "./time";

// A letter stays sealed until it is delivered, then the recipient opens it. Only `nextLetterState`
// moves a letter between states, and only `deliverAtFor` decides when it arrives.

/**
 * When a letter arrives. A new kind joins this list and gets its case in `deliverAtFor`. A
 * `together` letter has no time: it waits for the partners' next meeting (`letters.ts`). An
 * `open_when` letter has none either. Its recipient sees the envelope and opens it when the moment
 * on it comes.
 */
export const LETTER_DELIVERY_KINDS = ["now", "at", "morning", "together", "open_when"] as const;

export const LETTER_STATES = ["sealed", "delivered", "opened"] as const;
export type LetterState = (typeof LETTER_STATES)[number];
/** `open_when` is the recipient opening an `open_when` letter, which arrives by being opened. */
export type LetterEvent = "deliver" | "open" | "open_when";

const TRANSITIONS: Record<LetterState, Partial<Record<LetterEvent, LetterState>>> = {
  sealed: { deliver: "delivered", open_when: "opened" },
  delivered: { open: "opened" },
  opened: {},
};

/** The state `event` moves a letter to, or null when it does not apply, so a repeat changes nothing. */
export function nextLetterState(state: LetterState, event: LetterEvent): LetterState | null {
  return TRANSITIONS[state][event] ?? null;
}

/** The letter pushes' switch. A row from before letters existed has none, and that reads as on. */
export function lettersEnabled(preference: Pick<Doc<"notification_preferences">, "letters_enabled">): boolean {
  return preference.letters_enabled !== false;
}

/** Letters count code points, so "❤️" is two, the heart and the sign that makes it red. */
export const MAX_LETTER_BODY_CODE_POINTS = 2000;
/** What stands on an `open_when` envelope is padded to this many bytes, so its length says nothing. */
export const LETTER_OCCASION_BYTES = 256;

/** The most letters waiting to be opened that a read returns or a badge counts. */
export const MAX_WAITING_LETTERS = 50;
/** The most `open_when` letters one person can have unopened. A read returns all of them, so none is out of reach. */
export const MAX_LETTERS_FOR_LATER = 100;
/** The newest letters of each mailbox list that `get_letters` returns. */
export const MAILBOX_FIRST_PAGE = 25;
/** The most letters one page of `get_older_letters` returns. */
export const MAX_OLDER_PAGE = 50;
/** The due letters one run of the delivery sweep handles before it schedules the next page. */
export const DUE_LETTER_PAGE = 50;
/** How far ahead a letter may be set to arrive. A year, plus a day for a phone clock that runs ahead. */
export const MAX_LETTER_WAIT_MS = 366 * 86_400_000;
/** A morning letter arrives at this hour on the recipient's clock. */
export const MORNING_HOUR = 8;
/**
 * A letter for the next meeting that location has not delivered arrives at this hour on the
 * recipient's clock, on the first day of a visit planned ahead (`visitLetterTime`).
 */
export const VISIT_LETTER_HOUR = 20;
/**
 * How long before that hour a visit's first day must be set. On most days this is midnight on the
 * recipient's clock as the server reads it at that hour, so planning a visit on its own first day
 * brings no letter on unless the recipient's phone reports a zone further west before then.
 */
export const VISIT_LETTER_NOTICE_MS = 20 * 3_600_000;
/** How many UTC days back the delivery sweep looks for visits whose evening has brought letters on. */
export const VISIT_SWEEP_DAYS = 3;

/**
 * The instant `visit` brings on the letters for the next meeting that wait for someone in
 * `recipientTimeZone`: `VISIT_LETTER_HOUR` on its first day on their clock. Null when the first
 * day was set less than `VISIT_LETTER_NOTICE_MS` before then.
 */
export function visitLetterTime(
  visit: Pick<Doc<"visits">, "start_date" | "first_day_set_at">,
  recipientTimeZone: string,
): string | null {
  const at = zonedLocalToUtcMs(visit.start_date, recipientTimeZone, VISIT_LETTER_HOUR);
  return Date.parse(visit.first_day_set_at) <= at - VISIT_LETTER_NOTICE_MS ? new Date(at).toISOString() : null;
}

/**
 * The letters a visit brings on were written before `visitLetterTime` and before noon UTC on its
 * first day, when that day has begun in every time zone, since none is more than 12 hours behind
 * UTC. The composer offers a visit only while its first day is still ahead on one partner's
 * clock, so every letter it took for the visit was written before then, and a letter written
 * after the visit is never brought on by it when the recipient's clock moves west.
 */
export function visitLettersWrittenBefore(visit: Pick<Doc<"visits">, "start_date">, letterTime: string): string {
  const firstDayBegun = `${visit.start_date}T12:00:00.000Z`;
  return letterTime < firstDayBegun ? letterTime : firstDayBegun;
}

export type LetterDelivery = { kind: "now" } | { kind: "at"; at: string } | { kind: "morning" } | { kind: "together" } | { kind: "open_when" };

/**
 * The instant a letter arrives, worked out once when it is sent, or null for a letter that waits
 * for the next meeting or for the moment on its envelope. A set time that already passed, such as a send that waited offline,
 * arrives at once.
 */
export function deliverAtFor(delivery: LetterDelivery, nowMs: number, recipientTimeZone: string): string | null {
  switch (delivery.kind) {
    case "now":
      return new Date(nowMs).toISOString();
    case "at":
      return new Date(Math.max(Date.parse(delivery.at), nowMs)).toISOString();
    case "morning":
      return nextLocalHour(nowMs, recipientTimeZone, MORNING_HOUR);
    case "together":
    case "open_when":
      return null;
    default:
      return delivery satisfies never;
  }
}

/** When a letter was hidden during a visit, what it waits for (`letters.goodbye`). */
export type LetterGoodbye = NonNullable<Doc<"letters">["goodbye"]>;
/** The first evening apart starts here on the author's clock, as the app counts it (`LetterGoodbye.arrival`). */
const FIRST_EVENING_APART = { hour: 21, minute: 15 };

/**
 * The instant a hidden letter arrives when the visit it was hidden during ends on `lastDay`: the
 * time its author asked for, while the partners have parted by then, or the first later time with
 * the same clock time in the letter's zone.
 *
 * A time on the last day the author knew of is one they chose for that day, so it holds from the
 * start of `lastDay`. A time they asked for after it was for when the two are apart, so it holds
 * only from the evening of `lastDay`. Both are read on the author's clock, since they were on the
 * visit when they hid the letter. So 21:15 in New York, which is the night after in Oslo, stays the
 * night after the last day.
 */
export function goodbyeLetterTime(goodbye: LetterGoodbye, lastDay: string): number {
  const asked = Date.parse(goodbye.asked_at);
  const wasForApart = localDateOf(asked, goodbye.author_time_zone) > goodbye.last_day;
  const soonest = wasForApart
    ? zonedLocalToUtcMs(lastDay, goodbye.author_time_zone, FIRST_EVENING_APART.hour, FIRST_EVENING_APART.minute)
    : zonedLocalToUtcMs(lastDay, goodbye.author_time_zone);
  if (asked >= soonest) return asked;
  const clock = new Date(localWallClockMs(asked, goodbye.time_zone));
  const on = (day: string) => zonedLocalToUtcMs(day, goodbye.time_zone, clock.getUTCHours(), clock.getUTCMinutes());
  const day = localDateOf(soonest, goodbye.time_zone);
  const at = on(day);
  return at >= soonest ? at : on(addDaysToDate(day, 1));
}

/** The first `hour`:00 on the zone's clock strictly after `nowMs`. */
export function nextLocalHour(nowMs: number, timeZone: string, hour: number): string {
  const today = localDateOf(nowMs, timeZone);
  const todayAt = zonedLocalToUtcMs(today, timeZone, hour);
  const at = todayAt > nowMs ? todayAt : zonedLocalToUtcMs(addDaysToDate(today, 1), timeZone, hour);
  return new Date(at).toISOString();
}
