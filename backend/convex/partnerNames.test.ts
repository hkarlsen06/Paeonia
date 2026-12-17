/// <reference types="vite/client" />
import { describe, expect, test } from "vitest";

/**
 * Files that may name `display_name`, with the reason. The server holds no readable name: the column is gone, so a
 * partner's name in copy, an API field or a push can only come from a sealed value the phone opens.
 */
const MAY_READ_DISPLAY_NAME: Record<string, string> = {
  "./admin.ts": "operator tools, which show account names on purpose",
  "./lib/profileNames.ts": "sealed own and shared names on encrypted accounts",
  "./lib/dataExportProtection.ts": "names the sealed column the device opens for the owner's export",
  "./lib/reportEvidence.ts": "names the sealed column a reporter may disclose",
};

const sources = import.meta.glob(
  ["./**/*.ts", "!./**/*.test.ts", "!./_generated/**", "!./**/*.testing.ts", "!./**/*.testHelpers.ts", "!./**/*.setup.ts", "!./**/*.fixtures.ts"],
  { query: "?raw", import: "default", eager: true },
) as Record<string, string>;
const READS_DISPLAY_NAME = /(?<![A-Za-z0-9_])display_name(?![A-Za-z0-9_])/;

describe("partner names", () => {
  test("only the allow-listed files read display_name", () => {
    expect(Object.keys(sources).length).toBeGreaterThan(50);
    const offenders = Object.entries(sources)
      .filter(([path, text]) => !(path in MAY_READ_DISPLAY_NAME) && READS_DISPLAY_NAME.test(text))
      .map(([path]) => path)
      .sort();
    expect(
      offenders,
      "These files read display_name. The server holds no readable names. Seal the name on the phone, or add the file to MAY_READ_DISPLAY_NAME with a reason.",
    ).toEqual([]);
  });

  test("every allow-listed file still reads display_name", () => {
    const stale = Object.keys(MAY_READ_DISPLAY_NAME).filter((path) => !READS_DISPLAY_NAME.test(sources[path] ?? ""));
    expect(stale).toEqual([]);
  });
});
