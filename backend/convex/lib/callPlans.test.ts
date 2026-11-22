import { describe, expect, test } from "vitest";
import { nextOccurrenceMs, oneOffTimingAt, planInstantMs, reminderAtMs, weekdayOf, type PlanTiming } from "./callPlans";

const iso = (ms: number | null) => (ms === null ? null : new Date(ms).toISOString());

describe("planInstantMs", () => {
  test("an ordinary local time", () => {
    expect(iso(planInstantMs("2026-11-22", 20, 0, "Europe/Oslo"))).toBe("2026-11-22T19:00:00.000Z");
    expect(iso(planInstantMs("2026-07-05", 20, 0, "Europe/Oslo"))).toBe("2026-07-05T18:00:00.000Z");
  });

  test("a time the clocks skip moves to the next minute that exists", () => {
    // Oslo goes from 02:00 to 03:00 on 2026-03-29, at 01:00Z.
    expect(iso(planInstantMs("2026-03-29", 2, 30, "Europe/Oslo"))).toBe("2026-03-29T01:00:00.000Z");
    expect(iso(planInstantMs("2026-03-29", 2, 0, "Europe/Oslo"))).toBe("2026-03-29T01:00:00.000Z");
    expect(iso(planInstantMs("2026-03-29", 3, 0, "Europe/Oslo"))).toBe("2026-03-29T01:00:00.000Z");
    // New York goes from 02:00 to 03:00 on 2026-03-08, at 07:00Z.
    expect(iso(planInstantMs("2026-03-08", 2, 15, "America/New_York"))).toBe("2026-03-08T07:00:00.000Z");
  });

  test("a time that happens twice uses the first", () => {
    // Oslo goes from 03:00 back to 02:00 on 2026-10-25, at 01:00Z, so 02:30 comes at 00:30Z and 01:30Z.
    expect(iso(planInstantMs("2026-10-25", 2, 30, "Europe/Oslo"))).toBe("2026-10-25T00:30:00.000Z");
    // New York goes from 02:00 back to 01:00 on 2026-11-01, so 01:30 comes at 05:30Z and 06:30Z.
    expect(iso(planInstantMs("2026-11-01", 1, 30, "America/New_York"))).toBe("2026-11-01T05:30:00.000Z");
  });
});

describe("nextOccurrenceMs", () => {
  const sunday: PlanTiming = {
    repeat: "weekly",
    local_time: "20:00",
    time_zone_id: "Europe/Oslo",
    weekday: 0,
    skipped_dates: [],
  };

  test("a weekly plan's next time is strictly after the moment given", () => {
    expect(weekdayOf("2026-11-22")).toBe(0);
    expect(iso(nextOccurrenceMs(sunday, Date.parse("2026-11-20T12:00:00Z")))).toBe("2026-11-22T19:00:00.000Z");
    expect(iso(nextOccurrenceMs(sunday, Date.parse("2026-11-22T19:00:00Z")))).toBe("2026-11-29T19:00:00.000Z");
  });

  test("keeps the local time across a clock change", () => {
    // The Sunday after Oslo's clocks go back is 2026-11-01, an hour later in UTC than 2026-10-25.
    expect(iso(nextOccurrenceMs(sunday, Date.parse("2026-10-25T19:00:00Z")))).toBe("2026-11-01T19:00:00.000Z");
    expect(iso(nextOccurrenceMs(sunday, Date.parse("2026-10-20T00:00:00Z")))).toBe("2026-10-25T19:00:00.000Z");
  });

  test("leaves out skipped dates", () => {
    const skipping = { ...sunday, skipped_dates: ["2026-11-22", "2026-11-29"] };
    expect(iso(nextOccurrenceMs(skipping, Date.parse("2026-11-20T12:00:00Z")))).toBe("2026-12-06T19:00:00.000Z");
  });

  test("a weekday near midnight in a zone far from UTC", () => {
    const tokyo: PlanTiming = { ...sunday, time_zone_id: "Asia/Tokyo", local_time: "08:00" };
    // Sunday 08:00 in Tokyo is Saturday 23:00Z.
    expect(iso(nextOccurrenceMs(tokyo, Date.parse("2026-11-21T12:00:00Z")))).toBe("2026-11-21T23:00:00.000Z");
  });

  test("a one-off plan has one time, and none once it passed or was skipped", () => {
    const once: PlanTiming = { repeat: "once", local_time: "21:30", time_zone_id: "Europe/Oslo", date: "2026-11-22", skipped_dates: [] };
    expect(iso(nextOccurrenceMs(once, Date.parse("2026-11-22T12:00:00Z")))).toBe("2026-11-22T20:30:00.000Z");
    expect(nextOccurrenceMs(once, Date.parse("2026-11-22T20:30:00Z"))).toBeNull();
    expect(nextOccurrenceMs({ ...once, skipped_dates: ["2026-11-22"] }, Date.parse("2026-11-22T12:00:00Z"))).toBeNull();
  });

  test("a one-off plan from an ask keeps a time in the hour that happens twice", () => {
    // Oslo's 02:30 on 2026-10-25 comes at 00:30Z and again at 01:30Z. "In 10 min" at 01:20Z means the second.
    const timing = oneOffTimingAt(Date.parse("2026-10-25T01:30:00Z"), "Europe/Oslo");
    expect(timing).toMatchObject({ repeat: "once", local_time: "02:30", date: "2026-10-25" });
    expect(iso(nextOccurrenceMs(timing, Date.parse("2026-10-25T01:20:00Z")))).toBe("2026-10-25T01:30:00.000Z");
  });

  test("a weekly plan reminds 10 minutes before, a one-off plan at its time", () => {
    const at = Date.parse("2026-11-22T19:00:00Z");
    expect(iso(reminderAtMs({ repeat: "weekly" }, at))).toBe("2026-11-22T18:50:00.000Z");
    expect(iso(reminderAtMs({ repeat: "once" }, at))).toBe("2026-11-22T19:00:00.000Z");
  });
});
