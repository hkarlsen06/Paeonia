import { describe, expect, test } from "vitest";
import { visitPhase } from "./visits";

const visit = { start_date: "2026-11-20", end_date: "2026-11-23" };

describe("visitPhase", () => {
  test("the day before the start is upcoming, and the start day is ongoing", () => {
    expect(visitPhase(visit, "2026-11-19")).toBe("upcoming");
    expect(visitPhase(visit, "2026-11-20")).toBe("ongoing");
  });

  test("the end day is ongoing, and the day after it is ended", () => {
    expect(visitPhase(visit, "2026-11-23")).toBe("ongoing");
    expect(visitPhase(visit, "2026-11-24")).toBe("ended");
  });

  test("a one-day visit is ongoing on that day only", () => {
    const day = { start_date: "2026-11-20", end_date: "2026-11-20" };
    expect(visitPhase(day, "2026-11-19")).toBe("upcoming");
    expect(visitPhase(day, "2026-11-20")).toBe("ongoing");
    expect(visitPhase(day, "2026-11-21")).toBe("ended");
  });
});
