import { describe, expect, test } from "vitest";
import { modules } from "./test.setup";

const testSources = import.meta.glob(["./**/*.test.ts", "./**/*.setup.ts", "./**/*.testHelpers.ts", "./**/*.fixtures.ts"], {
  query: "?raw",
  import: "default",
  eager: true,
}) as Record<string, string>;

/** Public functions that no test calls. Each needs a reason a test cannot reach it. */
const UNTESTED: Record<string, string> = {};

async function publicFunctions(): Promise<string[]> {
  const found: string[] = [];
  for (const [path, load] of Object.entries(modules)) {
    const module = /^\.\/([A-Za-z0-9]+)\.ts$/.exec(path)?.[1];
    if (!module) continue;
    const exports = (await load()) as Record<string, { isPublic?: boolean } | undefined>;
    for (const [name, value] of Object.entries(exports)) {
      if (value?.isPublic === true) found.push(`${module}.${name}`);
    }
  }
  return found.sort();
}

describe("public backend functions", () => {
  test("every public function is called by a test", async () => {
    const functions = await publicFunctions();
    expect(functions.length).toBeGreaterThan(100);
    const text = Object.values(testSources).join("\n");
    const untested = functions.filter((name) => !(name in UNTESTED) && !new RegExp(`\\bapi\\.${name.replace(".", "\\.")}\\b`).test(text));
    expect(
      untested,
      "No test calls these public functions as api.<module>.<name>. Add a convex-test test that a caller without access is refused, or add the function to UNTESTED with the reason a test cannot reach it.",
    ).toEqual([]);
  });

  test("every UNTESTED entry is still a public function no test calls", async () => {
    const functions = new Set(await publicFunctions());
    const text = Object.values(testSources).join("\n");
    const stale = Object.keys(UNTESTED).filter(
      (name) => !functions.has(name) || new RegExp(`\\bapi\\.${name.replace(".", "\\.")}\\b`).test(text),
    );
    expect(stale).toEqual([]);
  });
});
