import { describe, expect, test } from "vitest";
import { visitPhase } from "./visits";

describe("visitPhase", () => {
  test("a one-day visit is ongoing on that day only", () => {
    const day = { start_date: "2026-11-20", end_date: "2026-11-20" };
    expect(visitPhase(day, "2026-11-19")).toBe("upcoming");
    expect(visitPhase(day, "2026-11-20")).toBe("ongoing");
    expect(visitPhase(day, "2026-11-21")).toBe("ended");
  });
});
