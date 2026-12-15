// Run with bun test scripts/check-encryption-coverage.test.mjs.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import test from "node:test";
import { fileURLToPath } from "node:url";

// Isolate mutations of the real Convex registrations in a fresh process. No
// checkout files, fixtures or deployments need to change for a drift probe.
function run(setup = "", expected = setup ? 1 : 0) {
  const code = `
    import schema from "./backend/convex/schema.ts";
    const tables = schema.tables;
    ${setup}
    await import("./scripts/check-encryption-coverage.mjs");
  `;
  const result = spawnSync("bun", ["-e", code], {
    cwd: fileURLToPath(new URL("../", import.meta.url)), encoding: "utf8",
  });
  if (result.error) throw result.error;
  assert.equal(result.status, expected, result.stderr || result.stdout);
  return result.stderr;
}

test("the current backend and relay match the reviewed inventory", () => {
  run();
});

test("a new field in the once-only streak transition must be reviewed", () => {
  const errors = run('const fields = tables.streak_rest_retirement.validator.fields; fields.extra = fields.retired_on;');
  assert.match(errors, /streak_rest_retirement needs classification: extra/);
});

test("an additional nested storage field requires review", () => {
  const errors = run(`
    tables.couple_notes.validator.fields.extra = tables.first_day_drafts.validator.fields.drawing;
  `);
  assert.match(errors, /couple_notes needs classification: extra\?\.bounds\?:any/);
});

test("a new operation with no arguments requires review", () => {
  const errors = run(`
    import { mock } from "bun:test";
    import { query } from "./backend/convex/_generated/server.js";
    mock.module("./backend/convex/monitoring.ts", () => ({
      authenticated: query({ args: {}, handler: () => true }),
      extra: query({ args: {}, handler: () => null }),
    }));
  `);
  assert.match(errors, /Public operation needs classification: monitoring\.extra/);
});

test("moving the same signature between recovery methods requires review", () => {
  const errors = run(`
    import { replace_vault } from "./backend/convex/encryption.ts";
    const args = JSON.parse(replace_vault.exportArgs());
    const methods = args.value.authorization.fieldType.value;
    const rotate = methods.find(method => method.value.kind.fieldType.value === "rotate");
    const released = methods.find(method => method.value.kind.fieldType.value === "released");
    released.value.signature = rotate.value.signature;
    delete rotate.value.signature;
    replace_vault.exportArgs = () => JSON.stringify(args);
  `);
  assert.match(errors, /encryption\.replace_vault needs classification: authorization\[released\]\.signature/);
  assert.match(errors, /encryption\.replace_vault is stale: authorization\[rotate\]\.signature/);
});

test("input types, typed arguments, approval scopes and HTTP handlers cannot silently change", () => {
  const errors = run(`
    import { mock } from "bun:test";
    import { mutation } from "./backend/convex/_generated/server.js";
    import { approvalScope } from "./backend/convex/lib/encryptionTables.ts";
    import http from "./backend/convex/http.ts";
    import { serve_media } from "./backend/convex/media.ts";
    mock.module("./backend/convex/monitoring.ts", () => ({
      authenticated: mutation({ args: { extra: tables.couple_notes.validator.fields.text }, handler: () => false }),
    }));
    approvalScope.members.push(tables.letters.validator.fields.state.members[0]);
    http.route({ path: "/extra", method: "GET", handler: serve_media });
  `);
  assert.match(errors, /monitoring\.authenticated operation type is now mutation/);
  assert.match(errors, /monitoring\.authenticated needs classification: extra/);
  assert.match(errors, /encryption\.request_device needs classification: scope:literal/);
  assert.match(errors, /HTTP route needs classification: GET \/extra/);
});

test("protected indexes, unredacted exports, extra upload purposes and relay rooms fail together", () => {
  const errors = run(`
    import { TABLE_EXPORTS } from "./backend/convex/lib/dataExportRegistry.ts";
    import { ALLOWED_CHANNELS } from "./relay/src/ticket.ts";
    tables.couple_notes.indexes.push({ fields: ["text"] });
    tables.couple_notes.searchIndexes.push({ searchField: "text" });
    tables.media_assets.validator.fields.upload_purpose.members.push(tables.letters.validator.fields.state.members[0]);
    TABLE_EXPORTS.encryption_accounts = { kind: "own", field: "user_id" };
    TABLE_EXPORTS.user_devices.hide = [];
    ALLOWED_CHANNELS.push("extra");
  `);
  assert.match(errors, /couple_notes\.text contains protected content/);
  assert.match(errors, /Search index needs classification: couple_notes\.text/);
  assert.match(errors, /encryption_accounts exposes backup/);
  assert.match(errors, /user_devices exposes push_token/);
  assert.match(errors, /Upload purpose needs classification/);
  assert.match(errors, /Relay room needs classification: extra/);
});

// Replace source text only for the checker's static inspection in the child
// process. No endpoint is called and the checked-out backend stays untouched.
function sourceDrift(changes) {
  return run(`
    import { mock } from "bun:test";
    import fs from "node:fs";
    const read = fs.readFileSync;
    const changes = ${JSON.stringify(changes)};
    mock.module("node:fs", () => ({
      ...fs,
      readFileSync(file, ...args) {
        let value = read(file, ...args);
        for (const [suffix, original, replacement] of changes) {
          const rooted = suffix.startsWith("ios/") || suffix.startsWith("docs/");
          const path = (rooted ? "/" : "/convex/") + suffix;
          if (!String(file).endsWith(path)) continue;
          if (!value.includes(original)) throw Error("stale coverage fixture " + suffix);
          value = value.replace(original, replacement);
        }
        return value;
      },
    }));
  `);
}

test("the guide identifies the regressions to rerun when an agreement or first-day gift changes", () => {
  const guide = "docs/backend/encryption-checks.md";
  const errors = sourceDrift([
    [guide, "(../../ios/PaeoniaAppTests/Encryption/EncryptionRewindRecoveryTests.swift)", "(moved)"],
    [guide, "(../../backend/convex/firstDayDrawingContinuity.test.ts)", "(moved)"],
  ]);
  assert.match(errors, /EncryptionRewindRecoveryTests\.swift.*verification guide/);
  assert.match(errors, /firstDayDrawingContinuity\.test\.ts.*verification guide/);
});

test("a protected read checks the same operation on the phone and in its handler", () => {
  const errors = sourceDrift([
    ["letters.ts", 'readerQuery("letters:get_letters"', 'readerQuery("letters:get_older_letters"'],
    ["ios/PaeoniaShared/Encryption/PaeoniaEncryption.swift", '"letters:get_letters"', '"letters:other"'],
  ]);
  assert.match(errors, /letters\.get_letters must check the active installation for its own route/);
  assert.match(errors, /Device reader routes needs classification: letters:get_letters/);
  assert.match(errors, /Device reader routes is stale: letters:other/);
});

test("the same HTTP handler cannot change the query, header or JSON fields it reads without review", () => {
  const errors = sourceDrift([
    ["legacyMedia.ts", 'request.headers.get("X-Paeonia-Phase")', 'request.headers.get("X-Other-Phase") ?? request.headers.get(otherKey)'],
    ["media.ts", 'params.get("grant")', 'params.get("extra")'],
    ["dataExport.ts", 'request.headers.get("X-Paeonia-Export-Proof")', 'params.get("X-Paeonia-Export-Proof")'],
    ["storekit.ts", "body?.signedPayload", "body?.otherPayload"],
  ]);
  assert.match(errors, /GET \/legacy-media needs classification: header:X-Other-Phase/);
  assert.match(errors, /GET \/legacy-media is stale: header:X-Paeonia-Phase/);
  assert.match(errors, /GET \/legacy-media needs classification: header:<dynamic>/);
  assert.match(errors, /GET \/media needs classification: query:extra/);
  assert.match(errors, /GET \/data-export needs classification: query:X-Paeonia-Export-Proof/);
  assert.match(errors, /POST \/apple\/server-notifications needs classification: body:otherPayload/);
});

test("history order, import audiences and the support media exclusion are independently reviewed", () => {
  const errors = sourceDrift([
    ["lib/releasedHistory.ts", "mindMeldWords, consensioSpots", "consensioSpots, mindMeldWords"],
    ["lib/releasedHistory.ts", '"report_snapshot", "problem_report_screenshot"', '"report_snapshot"'],
    ["lib/legacyDaily.ts", 'revision, body, 8_000, "g"', 'revision, body, 8_000, "s"'],
    ["lib/legacyMediaSource.ts", 'case "thread_media":', 'case "report_snapshot": case "thread_media":'],
  ]);
  assert.match(errors, /Released history source needs classification: 4:consensioSpots/);
  assert.match(errors, /Released history media exclusion is stale: problem_report_screenshot/);
  assert.match(errors, /Legacy import daily_question_answers needs classification: shared:daily_text/);
  assert.match(errors, /Legacy media purpose needs classification: report_snapshot/);
});

test("installation methods, new account import state and disclosure of ticket material need review", () => {
  const errors = run(`
    import { TABLE_EXPORTS } from "./backend/convex/lib/dataExportRegistry.ts";
    const fields = tables.encryption_accounts.validator.fields;
    fields.installation.fields.kind.members.push(tables.letters.validator.fields.state.members[0]);
    fields.import_progress.fields.extra = fields.backup;
    TABLE_EXPORTS.legacy_media_uploads = { kind: "own", field: "owner_user_id" };
    TABLE_EXPORTS.media_assets.hide = TABLE_EXPORTS.media_assets.hide.filter(key => key !== "reservation_previous_epoch_id");
  `);
  assert.match(errors, /encryption_accounts needs classification: installation\?\.kind:literal\(/);
  assert.match(errors, /encryption_accounts needs classification: import_progress\?\.extra/);
  assert.match(errors, /legacy_media_uploads exposes source_challenge/);
  assert.match(errors, /legacy_media_uploads exposes id/);
  assert.match(errors, /media_assets export now uses/);
});

test("changing an existing HTTP route to another registered handler requires review", () => {
  const errors = run(`
    import http from "./backend/convex/http.ts";
    import { serve_media } from "./backend/convex/media.ts";
    const routes = http.getRoutes();
    http.getRoutes = () => routes.map(([path, method, handler]) =>
      [path, method, path === "/legacy-media" ? serve_media : handler]);
  `);
  assert.match(errors, /GET \/legacy-media HTTP handler needs review: media\.serve_media/);
});

test("changing the import order or its default audience invalidates the inspected policy", () => {
  const errors = sourceDrift([
    ["legacyImport.ts", "...personalSources, ...planSources", "...planSources, ...personalSources"],
    ["lib/legacyDaily.ts", "first_day_drafts: drafts,\n  letters,", "letters,\n  first_day_drafts: drafts,"],
    ["lib/legacySource.ts", 'ImportField["audience"] = "s"', 'ImportField["audience"] = "p"'],
  ]);
  assert.match(errors, /Legacy import module needs classification: 0:planSources/);
  assert.match(errors, /Legacy import table needs classification: 13:letters/);
  assert.match(errors, /Legacy import thread_messages needs classification: personal:thread_body/);
});
