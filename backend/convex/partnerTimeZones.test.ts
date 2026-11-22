import { describe, expect, test } from "vitest";

// A time zone says roughly where a person is, so the partner gets it only while that person shares
// their location. Three screens sent it anyway by reading the stored zone themselves: the status
// sheet (43268e7b1), the Their time widget (0d7dee75a) and the letter composer (9ea9f9529).
const MAY_READ_TIME_ZONE: Record<string, string> = {
  "./lib/locationPause.ts": "shownPartnerTimeZone, the one way to the partner's zone",
  "./lib/streakDeadlines.ts": "knownMemberTimeZone, and streak deadlines that nobody sees",
  "./lib/streaks.ts": "compares the person's own zone before and after they change it",
  "./lib/coupleDays.ts": "picks the clock the couple's day runs on",
  "./lib/profiles.ts": "the person's own profile rows",
  "./pushQueue.ts": "the recipient's own quiet hours",
  "./admin.ts": "operator tools",
  "./lib/reviewAccess.ts": "creates the App Review demo partner",
  "./lib/callPlans.ts": "a call plan's own zone, for its next time",
  "./callPlans.ts": "a plan's zone, which the partner gets only with shownPartnerTimeZone",
  "./letters.ts": "delivery on the recipient's clock, and the composer's zone behind sharesLocation so a pause stays hidden",
  "./pairingReminders.ts": "the person's own quiet night",
  "./talk.ts": "the person's own clock for a plan they make",
  "./questionTime.ts": "when the person's own question time is due",
  "./dateReminders.ts": "the person's own reminder day",
  "./recap.ts": "the person's own recap week",
  "./streaks.ts": "streak deadlines that nobody sees",
  "./lib/together.ts": "which days count as together, never the zone itself",
  "./lib/subscriptionNotices.ts": "the subscriber's own renewal date",
};

const sources = import.meta.glob(
  ["./**/*.ts", "!./**/*.test.ts", "!./_generated/**", "!./**/*.testing.ts", "!./**/*.testHelpers.ts", "!./**/*.setup.ts", "!./**/*.fixtures.ts"],
  { query: "?raw", import: "default", eager: true },
) as Record<string, string>;
const READS_TIME_ZONE = /\.time_zone_id(?![A-Za-z0-9_])|\b(knownMemberTimeZone|resolveMemberStreakTimeZone)\s*\(/;

describe("partner time zones", () => {
  test("only the allow-listed files read a stored time zone", () => {
    expect(Object.keys(sources).length).toBeGreaterThan(50);
    const offenders = Object.entries(sources)
      .filter(([path, text]) => !(path in MAY_READ_TIME_ZONE) && READS_TIME_ZONE.test(text))
      .map(([path]) => path)
      .sort();
    expect(
      offenders,
      "These files read a stored time zone. Use shownPartnerTimeZone(ctx, coupleId, partnerId) from lib/locationPause.ts, which is null while the partner does not share their location, or add the file to MAY_READ_TIME_ZONE with a reason.",
    ).toEqual([]);
  });

  test("every allow-listed file still reads a stored time zone", () => {
    const stale = Object.keys(MAY_READ_TIME_ZONE).filter((path) => !READS_TIME_ZONE.test(sources[path] ?? ""));
    expect(stale).toEqual([]);
  });
});
