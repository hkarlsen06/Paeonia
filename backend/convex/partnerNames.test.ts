/// <reference types="vite/client" />
import { describe, expect, test } from "vitest";

/**
 * Files that may read `profiles.display_name`, with the reason. Everything else that puts a partner's
 * name in copy, an API field or a push must call `nameForViewer` (or `nameAndSourceForViewer`) from
 * `lib/partnerNames.ts`, because the viewer may have given the partner a nickname.
 */
const MAY_READ_DISPLAY_NAME: Record<string, string> = {
  "./schema.ts": "table definition",
  "./lib/partnerNames.ts": "the resolver",
  "./identity.ts": "the user's own profile",
  "./lib/profiles.ts": "the user's own profile rows",
  "./lib/auth.ts": "provider name sync into the user's own profile",
  "./lib/reviewAccess.ts": "creates the App Review demo partner",
  "./review.ts": "creates the App Review demo partner",
  "./admin.ts": "operator tools, which show account names on purpose",
  "./lib/reportTargets.ts": "moderation snapshots show the reported account name",
  "./lib/profileNames.ts": "sealed own and shared names on encrypted accounts",
  "./lib/encryptionTrust.ts": "checks whether a personal name needs an on-device import at first enrollment",
  "./lib/legacyPersonal.ts": "the owner-authorized import reads and replaces the owner's earlier name",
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
      "These files read display_name. Use nameForViewer(ctx, viewerUserId, subjectUserId) from lib/partnerNames.ts so the viewer's nickname for their partner applies, or add the file to MAY_READ_DISPLAY_NAME with a reason.",
    ).toEqual([]);
  });

  test("every allow-listed file still reads display_name", () => {
    const stale = Object.keys(MAY_READ_DISPLAY_NAME).filter((path) => !READS_DISPLAY_NAME.test(sources[path] ?? ""));
    expect(stale).toEqual([]);
  });
});
