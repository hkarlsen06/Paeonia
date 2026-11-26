#!/usr/bin/env node
import { execFileSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const root = execFileSync("git", ["rev-parse", "--show-toplevel"], { encoding: "utf8" }).trim();
const tracked = (...globs) =>
  execFileSync("git", ["ls-files", "-z", "--", ...globs], { cwd: root, encoding: "utf8" })
    .split("\0")
    .filter(Boolean);

const GAME_KINDS_FILE = "backend/convex/lib/validators.ts";
const RELAY_TICKET_FILE = "relay/src/ticket.ts";
const SWIFT_GAME_KIND_FILE = "ios/PaeoniaApp/Features/Games/Models/GameKind.swift";
const SWIFT_TRIAL_FILE = "ios/PaeoniaApp/Services/Subscription/PaeoniaSubscriptionModels.swift";
const BACKEND_TRIAL_FILE = "backend/convex/storekit.ts";
const FIRST_DAY_FILE = "backend/convex/lib/firstDay.ts";
const TERMS_VERSION_FILE = "backend/convex/lib/terms.ts";
const TERMS_TEXT_FILE = "marketing/src/lib/i18n/dictionaries/legal.en.ts";
const PACKAGE_PINS_FILE = "ios/Paeonia.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved";
const PACKAGE_LICENCES_FILE = "ios/PaeoniaApp/Resources/Licences/PackageLicences.txt";
const APP_STRINGS_FILE = "ios/PaeoniaApp/Resources/Localization/Localizable.xcstrings";
const SIRI_AI_GATE_FILE = "ios/SiriAI.xcconfig";
const appSwift = tracked("ios/PaeoniaApp/*.swift");
const iosSwift = tracked("ios/*.swift");
const systemQuestionFiles = tracked("backend/questions/system/*/question.md", "backend/questions/system/*/versions/*/version.md");
const userVisible = [
  ...tracked("*.xcstrings", "ios/app-store/metadata", "marketing/src", "marketing/static"),
  ...tracked("backend/convex/*.ts", "backend/convex/lib/*.ts").filter((path) => !/\.(test|testing|setup|fixtures)\.ts$|\/_generated\//.test(path)),
];

let base = root;
if (process.argv.includes("--staged")) {
  base = mkdtempSync(join(tmpdir(), "paeonia-repo-rules-"));
  process.on("exit", () => rmSync(base, { recursive: true, force: true }));
  const inputs = new Set([
    GAME_KINDS_FILE, RELAY_TICKET_FILE, SWIFT_GAME_KIND_FILE, SWIFT_TRIAL_FILE, BACKEND_TRIAL_FILE,
    FIRST_DAY_FILE, TERMS_VERSION_FILE, TERMS_TEXT_FILE, PACKAGE_PINS_FILE, PACKAGE_LICENCES_FILE, ...systemQuestionFiles, ...userVisible, ...iosSwift,
  ]);
  execFileSync("git", ["checkout-index", "-z", "--stdin", `--prefix=${base}/`], { cwd: root, input: [...inputs].join("\0") });
}
const read = (path) => readFileSync(join(base, path), "utf8");

const failures = [];
const fail = (message) => failures.push(message);

function quotedList(path, pattern) {
  const block = read(path).match(pattern)?.[1];
  if (!block) throw new Error(`${path}: could not find the list (${pattern})`);
  return [...block.matchAll(/"([a-z_]+)"/g)].map((match) => match[1]);
}

function sameSet(name, expected, actual) {
  const missing = expected.filter((kind) => !actual.includes(kind));
  const extra = actual.filter((kind) => !expected.includes(kind));
  if (missing.length || extra.length) {
    fail(`${name} differs from GAME_KINDS. Missing: ${missing.join(", ") || "none"}. Extra: ${extra.join(", ") || "none"}.`);
  }
}

for (const path of userVisible.filter((path) => path.startsWith("backend/convex/") && path !== "backend/convex/lib/functions.ts")) {
  const generated = read(path).match(/import\s*\{([^}]*)\}\s*from\s*"(?:\.\.?\/)+_generated\/server"/g) ?? [];
  if (generated.some((line) => /[{,\s]mutation[,\s}]/.test(line))) {
    fail(`${path} takes \`mutation\` from _generated/server. Take it from lib/functions.ts, which limits how often one account can call.`);
  }
}

const gameKinds = quotedList(GAME_KINDS_FILE, /export const GAME_KINDS = \[([^\]]*)\]/);
const relayChannels = quotedList(RELAY_TICKET_FILE, /export const ALLOWED_CHANNELS[^=]*= \[([^\]]*)\]/);
const swiftKinds = [...read(SWIFT_GAME_KIND_FILE).matchAll(/^\s*case \w+ = "([a-z_]+)"/gm)].map(
  (match) => match[1],
);
const NON_GAME_CHANNELS = ["call", "presence"];
sameSet(
  "ALLOWED_CHANNELS in relay/src/ticket.ts (without `call` and `presence`)",
  gameKinds,
  relayChannels.filter((channel) => !NON_GAME_CHANNELS.includes(channel)),
);
for (const channel of NON_GAME_CHANNELS) {
  if (!relayChannels.includes(channel)) fail(`ALLOWED_CHANNELS in relay/src/ticket.ts must list \`${channel}\`.`);
}
sameSet("GameKind in ios/PaeoniaApp/Features/Games/Models/GameKind.swift", gameKinds, swiftKinds);

// "Connect Four" is a Hasbro trademark, so no text a person reads may use it.
const trademark = /connect\s+(four|4)\b/i;
for (const path of userVisible) {
  read(path)
    .split("\n")
    .forEach((line, index) => {
      if (path.endsWith(".ts") && /^\s*(\/\/|\/?\*)/.test(line)) return;
      if (trademark.test(line)) fail(`${path}:${index + 1} says "Connect Four". Use "Four in a Row".`);
    });
}

const BLAMES_CONNECTION =
  /check your connection|you'?re offline|you are offline|^offline\b|connect to the internet|when you'?re (back )?(online|connected)|once you'?re (back )?(online|connected)|needs? a connection|waiting for a connection|connection lost|when you have a connection/i;
const connectionCopy = new Map();
for (const [key, entry] of Object.entries(JSON.parse(read(APP_STRINGS_FILE)).strings)) {
  if (!BLAMES_CONNECTION.test(entry.localizations?.en?.stringUnit?.value ?? key)) continue;
  const [first, ...rest] = key.split(/[^A-Za-z0-9]+/);
  connectionCopy.set(first + rest.map((part) => part.charAt(0).toUpperCase() + part.slice(1)).join(""), key);
}
for (const path of appSwift) {
  const lines = read(path).split("\n");
  lines.forEach((line, index) => {
    if (/^\s*\/\//.test(line)) return;
    for (const [, symbol] of line.matchAll(/\.([a-z][A-Za-z0-9]*)\b/g)) {
      if (!connectionCopy.has(symbol)) continue;
      const context = lines
        .slice(Math.max(0, index - 3), index + 1)
        .filter((nearby) => !/^\s*\/\//.test(nearby))
        .join("\n")
        .replace(/\.[a-z][A-Za-z0-9]*\b/g, (reference) => (connectionCopy.has(reference.slice(1)) ? "" : reference));
      if (/offline|waitingForNetwork/i.test(context)) continue;
      fail(
        `${path}:${index + 1} shows "${connectionCopy.get(symbol)}", which blames the connection, outside an offline branch. ` +
          "Classify the error with PaeoniaFailure(error) and show it only for .offline. Other failures say something went wrong, such as .commonActionFailedMessage.",
      );
    }
  });
}

const swiftTrialDays = read(SWIFT_TRIAL_FILE).match(
  /static let reminderDaysBeforeEnd = (\d+)/,
)?.[1];
const backendTrialDays = read(BACKEND_TRIAL_FILE).match(/const TRIAL_REMINDER_DAYS_BEFORE_END = (\d+)/)?.[1];
if (!swiftTrialDays || !backendTrialDays) {
  fail("Could not find PaeoniaFreeTrial.reminderDaysBeforeEnd or TRIAL_REMINDER_DAYS_BEFORE_END.");
} else if (swiftTrialDays !== backendTrialDays) {
  fail(
    `PaeoniaFreeTrial.reminderDaysBeforeEnd is ${swiftTrialDays} but TRIAL_REMINDER_DAYS_BEFORE_END in backend/convex/storekit.ts is ${backendTrialDays}.`,
  );
}

const MONTHS = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];
const termsVersion = read(TERMS_VERSION_FILE).match(/export const TERMS_VERSION = "(\d{4}-\d{2}-\d{2})"/)?.[1];
const termsUpdated = read(TERMS_TEXT_FILE).match(/\n  terms: \{[\s\S]*?\n    updated: 'Last updated (\d{1,2}) (\w+) (\d{4})'/);
if (!termsVersion || !termsUpdated || !MONTHS.includes(termsUpdated[2])) {
  fail(`Could not find TERMS_VERSION in ${TERMS_VERSION_FILE} or the terms' "Last updated" date in ${TERMS_TEXT_FILE}.`);
} else {
  const [, day, month, year] = termsUpdated;
  const termsDate = `${year}-${String(MONTHS.indexOf(month) + 1).padStart(2, "0")}-${day.padStart(2, "0")}`;
  if (termsVersion !== termsDate) {
    fail(`TERMS_VERSION in ${TERMS_VERSION_FILE} is ${termsVersion} but the terms in ${TERMS_TEXT_FILE} say ${termsDate}.`);
  }
}

const firstDayKey = read(FIRST_DAY_FILE).match(/export const FIRST_DAY_QUESTION_KEY = "([a-z0-9_]+)"/)?.[1];
if (!firstDayKey) {
  fail(`Could not find FIRST_DAY_QUESTION_KEY in ${FIRST_DAY_FILE}.`);
} else {
  const questionDir = `backend/questions/system/${firstDayKey}/`;
  const frontmatter = (path) => read(path).match(/^---\n([\s\S]*?)\n---/)?.[1] ?? "";
  const statusOf = (path) => frontmatter(path).match(/^status: (\w+)$/m)?.[1];
  const kindsOf = (path) => frontmatter(path).match(/^answer_kinds:\n((?:\s+- \w+\n?)+)/m)?.[1].match(/\w+/g) ?? [];
  const questionFile = `${questionDir}question.md`;
  const activeVersions = systemQuestionFiles.filter(
    (path) => path.startsWith(`${questionDir}versions/`) && statusOf(path) === "active",
  );
  const textOnly = activeVersions.length > 0 && activeVersions.every((path) => kindsOf(path).join() === "text");
  if (!systemQuestionFiles.includes(questionFile) || statusOf(questionFile) !== "active" || !textOnly) {
    fail(
      `FIRST_DAY_QUESTION_KEY in ${FIRST_DAY_FILE} is "${firstDayKey}", but ${questionDir} has no active question with an active text-only version. ` +
        "Point the constant at a system question whose question.md and active version.md say `status: active` and whose answer_kinds is only `text`, or restore that question.",
    );
  }
}

// Xcode 27.2's SDK can't compile iOS 27.3 APIs, so while the gate exists they sit inside #if SIRI_AI.
if (tracked(SIRI_AI_GATE_FILE).length) {
  for (const path of iosSwift) {
    const open = [];
    read(path)
      .split("\n")
      .forEach((line, index) => {
        const directive = line.match(/^\s*#(if|elseif|else|endif)\b\s*(.*)$/);
        if (directive) {
          const [, keyword, condition] = directive;
          if (keyword === "if") open.push(/^\(?\s*SIRI_AI\s*\)?\s*(\/\/.*)?$/.test(condition.trim()));
          else if (keyword === "endif") open.pop();
          else open[open.length - 1] = false;
          return;
        }
        if (/^\s*\/\//.test(line) || open.includes(true)) return;
        const version = line.match(/[@#]available\([^)]*\biOS\w*\s*(?:,\s*introduced:\s*)?(\d+)(?:\.(\d+))?/);
        if (version && Number(version[1]) * 100 + Number(version[2] ?? 0) >= 2703) {
          fail(`${path}:${index + 1} needs iOS ${version[1]}.${version[2] ?? 0}, which Xcode 27.2's SDK can't compile. Wrap it in \`#if SIRI_AI\` ... \`#endif\` (${SIRI_AI_GATE_FILE}).`);
        }
      });
  }
}

// A sound outside Games belongs to the Sound effects switch, not the Game sounds one.
for (const path of appSwift.filter((path) => !path.startsWith("ios/PaeoniaApp/Features/Games/"))) {
  read(path)
    .split("\n")
    .forEach((line, index) => {
      if (/^\s*\/\//.test(line)) return;
      if (/GameSound\.\w+\.play\((?!in: \.app\b)/.test(line)) {
        fail(`${path}:${index + 1} plays a GameSound outside Features/Games without \`in: .app\`. Pass \`in: .app\` so the Sound effects switch can turn it off.`);
      }
    });
}

const licenceHeadings = read(PACKAGE_LICENCES_FILE)
  .split("\n\f\n")
  .map((entry) => entry.split("\n", 1)[0]);
const pinHeadings = JSON.parse(read(PACKAGE_PINS_FILE)).pins.map(
  ({ location, state }) => `${location.replace(/\/$/, "").split("/").pop().replace(/\.git$/, "")} ${state.version ?? state.revision.slice(0, 12)}`,
);
if ([...licenceHeadings].sort().join("\n") !== [...pinHeadings].sort().join("\n")) {
  fail(`${PACKAGE_LICENCES_FILE} does not match Package.resolved. Run ios/Scripts/collect-package-licences.py.`);
}

if (failures.length) {
  for (const message of failures) console.error(`check-repo-rules: ${message}`);
  process.exit(1);
}
console.log("check-repo-rules: ok");
