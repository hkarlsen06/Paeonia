import { describe, expect, test } from "vitest";
import { newTest } from "../test.setup";
import { NOTIFICATION_KINDS } from "./notifications";
import {
  GAME_PUSH_COPY,
  liveActivityAlert,
  notificationAlertBody,
  notificationAlertTitle,
  subscriptionTrialReminderBody,
} from "./notificationCopy";

const APP_NAME = /paeonia/i;

/** Push copy that names the app on purpose, keyed `<kind>.title` or `<kind>.body`. */
const MAY_NAME_APP: Record<string, string> = {
  "subscription_payment_failed.body": "it says which subscription needs a new payment method",
  "subscription_running.body": "the confirmation names the subscription that renews",
  "subscription_ending.title": "both partners are told which subscription is ending",
};

const LOCALES = ["en", "nb"] as const;
const DAY = 86_400_000;
const NOW = Date.parse("2026-10-10T12:00:00.000Z");

const gameSteps = Object.values(GAME_PUSH_COPY).flatMap((game) => Object.keys(game.en.steps ?? {}));
const otherChoices: Record<string, unknown[]> = {
  step: [...new Set([...gameSteps, "requested", "restored", "paired"])],
  own_subscription: [true, false],
  days_left: [1, 3],
  case_kind: ["correction_request", "problem_report", "other"],
  reminder: [
    "partner_birthday_soon", "partner_birthday_today", "own_birthday", "anniversary_soon", "milestone", "countdown",
    "visit_tomorrow",
  ],
  milestone: ["first_month", "half_year", "years", "days"],
  years: [1, 2],
  days: [100, 1000],
  count: [1, 2],
  route: ["recap"],
  talk_answer: ["in_10_min", "tonight"],
  planned_for: [new Date(NOW).toISOString()],
  at_time: [true, false],
  partner_checked_in: [true, false],
  question_count: [1, 2],
  target_kind: ["story", "memory", "widget_drawing", "draw_and_guess_round", "exquisite_corpse_figure", "story_chain_story"],
  emoji: ["❤️"],
  expires_at: [0, 1, 2].map((offset) => new Date(NOW + offset * DAY).toISOString()),
  next_activity_deadline_at: [0, 1, 2].map((offset) => new Date(NOW + offset * DAY).toISOString()),
};

/** Payloads that reach every wording of every kind: one field varied at a time, and every game with every step. */
function payloadVariants(): Record<string, unknown>[] {
  const variants: Record<string, unknown>[] = [{}];
  for (const [field, values] of Object.entries(otherChoices)) {
    for (const value of values) variants.push({ [field]: value });
  }
  for (const [game_kind, copy] of Object.entries(GAME_PUSH_COPY)) {
    variants.push({ game_kind });
    for (const step of Object.keys(copy.en.steps ?? {})) variants.push({ game_kind, step });
  }
  return variants;
}

describe("push copy", () => {
  test("never names the app, except the subscription notices", async () => {
    const t = newTest();
    const variants = payloadVariants();
    const namesApp = new Set<string>();
    let rendered = 0;
    await t.run(async (ctx) => {
      for (const kind of NOTIFICATION_KINDS) {
        for (const locale of LOCALES) {
          for (const variant of variants) {
            const payload = { type: kind, renews_on: "2027-05-18", ...variant };
            const title = await notificationAlertTitle(ctx, "", kind, payload, locale);
            const body = notificationAlertBody(kind, payload, locale);
            if (APP_NAME.test(title)) namesApp.add(`${kind}.title`);
            if (body !== null && APP_NAME.test(body)) namesApp.add(`${kind}.body`);
            rendered++;
          }
        }
      }
    });
    expect(rendered).toBe(NOTIFICATION_KINDS.length * LOCALES.length * variants.length);
    expect(
      [...namesApp].filter((field) => !(field in MAY_NAME_APP)).sort(),
      "These pushes name the app. iOS already shows its name on the alert, so say what is waiting instead, or add the field to MAY_NAME_APP with the reason it needs the name.",
    ).toEqual([]);
    expect([...Object.keys(MAY_NAME_APP)].filter((field) => !namesApp.has(field))).toEqual([]);
  });

  test("never names the app in the trial reminder, a live activity or a game's copy", () => {
    const texts: string[] = [];
    for (const locale of LOCALES) {
      for (const waiting of [true, false]) texts.push(subscriptionTrialReminderBody({ days_left: 1 }, locale, waiting));
      for (const [kind, copy] of Object.entries(GAME_PUSH_COPY)) {
        const language = copy[locale];
        texts.push(language.name, language.turnReadyBody ?? "", language.resultBody ?? "", language.resultTitle?.("A") ?? "");
        for (const step of Object.values(language.steps ?? {})) texts.push(step.title("A"), step.body);
        for (const turn of ["yours", "theirs"] as const) {
          const alert = liveActivityAlert(kind as keyof typeof GAME_PUSH_COPY, turn, null, locale);
          texts.push(alert.title, alert.body);
        }
      }
    }
    expect(texts.filter((text) => APP_NAME.test(text))).toEqual([]);
  });
});
