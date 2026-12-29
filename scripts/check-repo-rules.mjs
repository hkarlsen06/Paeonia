#!/usr/bin/env node
import { execFileSync, spawnSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { join, posix } from "node:path";

const root = execFileSync("git", ["rev-parse", "--show-toplevel"], { encoding: "utf8" }).trim();
const tracked = (...globs) =>
  execFileSync("git", ["ls-files", "-z", "--", ...globs], { cwd: root, encoding: "utf8" })
    .split("\0")
    .filter(Boolean);

const GAME_KINDS_FILE = "backend/convex/lib/validators.ts";
const RELAY_TICKET_FILE = "relay/src/ticket.ts";
const BACKEND_TICKET_FILE = "backend/convex/lib/liveTicket.ts";
const SWIFT_GAME_KIND_FILE = "ios/PaeoniaApp/Features/Games/Models/GameKind.swift";
const SWIFT_MARK_FILE = "ios/PaeoniaApp/Shared/DesignSystem/Components/PaeoniaMarkPaths.swift";
const FIRST_DAY_FILE = "backend/convex/lib/firstDay.ts";
const TERMS_VERSION_FILE = "backend/convex/lib/terms.ts";
const TERMS_TEXT_FILE = "marketing/src/lib/i18n/dictionaries/legal.en.ts";
const PACKAGE_PINS_FILE = "ios/Paeonia.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved";
const PACKAGE_LICENCES_FILE = "ios/PaeoniaApp/Resources/Licences/PackageLicences.txt";
const APP_STRINGS_FILE = "ios/PaeoniaApp/Resources/Localization/Localizable.xcstrings";
const appSwift = tracked("ios/PaeoniaApp/*.swift");
const iosSwift = tracked("ios/*.swift");
const MARK_RECOLOURED_SVGS = /\/(base-darkened|composite-preview|light-float)\.svg$/;
const systemQuestionFiles = tracked("backend/questions/system/*/question.md", "backend/questions/system/*/versions/*/version.md");
const userVisible = [
  ...tracked("*.xcstrings", "ios/app-store/metadata", "marketing/src", "marketing/static"),
  ...tracked("backend/convex/*.ts", "backend/convex/lib/*.ts").filter((path) => !/\.(test|testing|setup|fixtures)\.ts$|\/_generated\//.test(path)),
];

const staged = process.argv.includes("--staged");
const contents = new Map();
let indexBlobs;
function load(paths) {
  const todo = [...new Set(paths)].filter((path) => !contents.has(path));
  if (!todo.length) return;
  if (!staged) {
    for (const path of todo) contents.set(path, readFileSync(join(root, path), "utf8"));
    return;
  }
  indexBlobs ??= new Map(
    execFileSync("git", ["ls-files", "-s", "-z"], { cwd: root, encoding: "utf8", maxBuffer: 1 << 28 })
      .split("\0")
      .filter(Boolean)
      .map((entry) => [entry.split("\t")[1], entry.split(" ")[1]]),
  );
  const shas = todo.map((path) => {
    if (!indexBlobs.has(path)) throw new Error(`${path} is not in the index`);
    return indexBlobs.get(path);
  });
  const out = execFileSync("git", ["cat-file", "--batch"], { cwd: root, input: `${shas.join("\n")}\n`, maxBuffer: 1 << 30 });
  let at = 0;
  for (const path of todo) {
    const header = out.indexOf("\n", at);
    const size = Number(out.toString("latin1", at, header).split(" ")[2]);
    contents.set(path, out.toString("utf8", header + 1, header + 1 + size));
    at = header + size + 2;
  }
}
const read = (path) => {
  load([path]);
  return contents.get(path);
};
load([
  GAME_KINDS_FILE, RELAY_TICKET_FILE, BACKEND_TICKET_FILE, SWIFT_GAME_KIND_FILE,
  FIRST_DAY_FILE, TERMS_VERSION_FILE, TERMS_TEXT_FILE, SWIFT_MARK_FILE, PACKAGE_PINS_FILE, PACKAGE_LICENCES_FILE, ...systemQuestionFiles, ...userVisible, ...iosSwift,
]);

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

// The relay refuses the tickets a revocation predates by subtracting the lifetime Convex gave them.
// With a shorter number in the relay, a ticket signed before the relationship ended still opens a room.
const ticketLifetime = (path, name) => {
  const value = read(path).match(new RegExp(`const ${name} = ([0-9_]+);`))?.[1];
  if (!value) throw new Error(`${path}: could not find ${name}`);
  return Number(value.replaceAll("_", ""));
};
if (ticketLifetime(BACKEND_TICKET_FILE, "LIVE_TICKET_TTL_MS") !== ticketLifetime(RELAY_TICKET_FILE, "TICKET_TTL_MS")) {
  fail(`LIVE_TICKET_TTL_MS in ${BACKEND_TICKET_FILE} and TICKET_TTL_MS in ${RELAY_TICKET_FILE} differ. Set both to the same number of milliseconds.`);
}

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
const appStrings = JSON.parse(read(APP_STRINGS_FILE));
for (const [key, entry] of Object.entries(appStrings.strings)) {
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

const MARK_ROLES = ["sidePetal", "darkFold", "lightPetal"];
const markSwift = read(SWIFT_MARK_FILE);
const roleByFill = Object.fromEntries(
  [...markSwift.matchAll(/case \.(sidePetal|darkFold|lightPetal): 0x([0-9A-Fa-f_]{6,8})/g)].map(([, role, hex]) => [
    `#${hex.replaceAll("_", "").toLowerCase()}`,
    role,
  ]),
);
const swiftHalves = [
  ...markSwift.matchAll(
    /static let (left|right) = HalfSource\(\s*sidePetal: "([^"]+)",\s*darkFold: "([^"]+)",\s*lightPetal: "([^"]+)"\s*\)/g,
  ),
].map(([, half, sidePetal, darkFold, lightPetal]) => ({ half, sidePetal, darkFold, lightPetal }));

if (Object.keys(roleByFill).length !== 3 || swiftHalves.map((h) => h.half).join() !== "left,right") {
  fail(
    `${SWIFT_MARK_FILE}: could not read the three role fills and the left and right HalfSource literals. ` +
      "Keep `case .role: 0x…` on one line and `static let left = HalfSource(sidePetal: …, darkFold: …, lightPetal: …)` in that order.",
  );
} else {
  const markStarts = swiftHalves.flatMap((half) => MARK_ROLES.map((role) => `d="${half[role].match(/^M[^a-zA-Z]+/)[0]}`));
  const markSvgs = tracked("*.svg").filter((path) => !MARK_RECOLOURED_SVGS.test(path));
  load(markSvgs);
  for (const path of markSvgs.filter((candidate) => markStarts.some((start) => read(candidate).includes(start)))) {
    const svg = read(path);
    const fills = Object.fromEntries(
      [...svg.matchAll(/\.(\w+)\s*\{\s*fill:\s*(#[0-9a-fA-F]{6})/g)].map(([, cls, hex]) => [cls, hex.toLowerCase()]),
    );
    const paths = [...svg.matchAll(/<path class="(\w+)" d="([^"]+)"/g)].map(([, cls, d]) => ({
      role: roleByFill[fills[cls]],
      d,
    }));
    if (paths.length !== 6) {
      fail(`${path} has ${paths.length} mark paths, not 6. PaeoniaMarkPaths.swift draws six: two halves of three.`);
      continue;
    }
    for (const { d } of paths) {
      if (/[^Mlc Z0-9.,\-\s]/.test(d)) {
        fail(
          `${path} uses a path command other than M, l, c and Z. PaeoniaMarkPaths.parse reads only those: ` +
            "re-export the SVG with relative curves, or teach parse the command and this check together.",
        );
      }
    }
    swiftHalves.forEach((half, index) => {
      MARK_ROLES.forEach((role, at) => {
        const piece = paths[index * 3 + at];
        if (piece.role !== role) {
          fail(
            `${path}: the ${half.half} half's piece ${at + 1} is filled as ${piece.role ?? "an unknown colour"}, ` +
              `but PaeoniaMarkPaths.swift paints ${role} there. Match the fills in PaeoniaMarkPaths.Role.fillHex to the SVG.`,
          );
        } else if (piece.d !== half[role]) {
          fail(
            `${path}: the ${half.half} ${role} path differs from PaeoniaMarkPaths.swift. The paywall header and its arrival ` +
              "draw the mark from the Swift copy, so paste the SVG's d attribute into PaeoniaMarkPaths.swift verbatim " +
              "(or, if the SVG is wrong, fix the SVG).",
          );
        }
      });
    });
  }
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

const allFiles = tracked();
const fileSet = new Set(allFiles);
const isBackendSource = (path) => /^backend\/convex\/.*\.ts$/.test(path) && !/\.(test|testing|setup|fixtures)\.ts$|\/_generated\//.test(path);
const isIosSwift = (path) => /^ios\/.*\.swift$/.test(path);
const isEntitlements = (path) => path.endsWith(".entitlements");
const isPbxproj = (path) => path.endsWith("/project.pbxproj");
const isJsTest = (path) => /^(backend|relay|marketing)\/.*\.(test|spec)\.[cm]?[jt]s$/.test(path);
const isDeveloperScenario = (path) => /^ios\/PaeoniaApp\/App\/DeveloperScenarios\/.*\.swift$/.test(path);
const isHomepageCopy = (path) => /^marketing\/src\/lib\/i18n\/dictionaries\/marketing\.(en|no)\.ts$/.test(path);
const lib = (name) => `backend/convex/lib/${name}`;
const PALETTE_FILE = "ios/PaeoniaShared/PaeoniaPalette.swift";
const COLORS_FILE = "ios/PaeoniaApp/Shared/DesignSystem/PaeoniaColors.swift";
const isAppColorCode = (path) => /^ios\/(PaeoniaApp|PaeoniaWidget|PaeoniaShare|PaeoniaShared|PaeoniaNotificationService)\/.*\.swift$/.test(path);

// Each rule bans `line` in the tracked files `files` selects, except in `allow` (a path, or a directory ending in "/").
// `code` ignores comment lines.
const LINE_RULES = [
  {
    files: (path) => /^(backend|scripts|\.github)\/|(^|\/)\.env|\.(toml|ya?ml)$/.test(path) && !/\.(png|jpe?g|webp|caf|m4a|mp4|zip)$/.test(path),
    allow: [],
    line: /CONVEX_SELF_HOSTED_ADMIN_KEY\s*[=:]\s*["']?[A-Za-z0-9|_-]{20,}/,
    message: "commits the hosted backend's admin key. Keep CONVEX_SELF_HOSTED_ADMIN_KEY in the shell environment, and rotate the key if this was pushed.",
  },
  {
    files: isBackendSource,
    allow: [lib("auth.ts")],
    line: /\.insert\(\s*"users"/,
    message: "inserts a users row. Create users in ensureCurrentUser in lib/auth.ts.",
  },
  {
    files: isBackendSource,
    allow: [lib("auth.ts")],
    line: /\.insert\(\s*"profiles"/,
    message: "inserts a profiles row. Create profiles in ensureCurrentUser in lib/auth.ts.",
  },
  {
    files: isBackendSource,
    allow: [lib("notifications.ts")],
    line: /\.insert\(\s*"(?:notification_outbox|widget_push_outbox)"/,
    message: "inserts an outbox row. Queue pushes through the helpers in lib/notifications.ts.",
  },
  {
    files: isBackendSource,
    allow: [lib("dailyAnswers.ts")],
    line: /\.insert\(\s*"(?:daily_question_answers|daily_answer_(?:text|media|partner_choice|option_choice))"/,
    message: "inserts a daily answer row. Write answers through lib/dailyAnswers.ts.",
  },
  {
    files: isBackendSource,
    allow: [lib("auth.ts"), "backend/convex/dataExport.ts", "backend/convex/dataExportStatus.ts", "backend/convex/identity.ts"],
    line: /\brequireUserIdIncluding(?:Banned|Deleted)\b/,
    message: "reads a banned or deleted user as signed in. A banned user reads as signed out, so call requireUserId. Only data export and account deletion may call this.",
  },
  {
    files: (path) => isBackendSource(path) && /^backend\/convex\/[^/]+\.ts$/.test(path),
    line: /^export const (?![a-z][a-z0-9_]* =)\w+ = (?:query|mutation|action|internalQuery|internalMutation|internalAction)\(/,
    message: "is a Convex function whose name is not snake_case. Name it like get_access_snapshot, because the app calls it by that name.",
  },
  {
    files: isBackendSource,
    // dataExportBuild.ts and lib/callPlans.ts still call new Date().toISOString(). Move them to nowIso() and drop them here.
    allow: [lib("time.ts"), "backend/convex/dataExportBuild.ts", lib("callPlans.ts")],
    line: /new Date\(\)\.toISOString\(\)/,
    message: "reads the clock with new Date().toISOString(). Call nowIso() from lib/time.ts.",
  },
  {
    files: isBackendSource,
    allow: ["backend/convex/backup.ts"],
    line: /\bstorage\.getUrl\(/,
    message: "hands out a storage URL. Never give the app storage URLs. Use the signed GET /media links (get_media_signed_url).",
  },
  {
    files: isJsTest,
    line: /\b(?:test|it|describe)\.(?:only|skip)\(/,
    message: "focuses or skips a test. Fix the test or the code instead.",
  },
  {
    files: isIosSwift,
    allow: ["ios/PaeoniaAppUITests/GridlinesCapture.swift", "ios/PaeoniaAppUITests/SimulatorOrientation.swift"],
    line: /\bXCTSkip\w*\(/,
    code: true,
    message: "skips a test. Fix the test or the code instead.",
  },
  {
    files: (path) => /^(marketing\/src|functions)\//.test(path),
    line: /api\.paeonia\.no|convex|CLERK_SECRET/i,
    message: "reaches the backend or its keys. Backend traffic does not go through the marketing app. See docs/marketing/app-contract.md.",
  },
  {
    files: isIosSwift,
    allow: ["ios/PaeoniaApp/", "ios/PaeoniaAppTests/"],
    line: /^\s*(?:@preconcurrency\s+)?import\s+ConvexMobile\b/,
    message: "imports ConvexMobile outside the app target. The widget and notification extensions stay HTTP-only, so use ConvexMobile only under ios/PaeoniaApp.",
  },
  {
    files: isPbxproj,
    line: /CURRENT_PROJECT_VERSION = /,
    message: "sets CURRENT_PROJECT_VERSION in the project. scripts/generate-ios-build-number.sh generates the build number.",
  },
  {
    files: isPbxproj,
    line: /ASSETCATALOG_COMPILER_APPICON_NAME = (?!paeonia_app;)/,
    message: "does not use the layered app icon. Set ASSETCATALOG_COMPILER_APPICON_NAME = paeonia_app (ios/PaeoniaApp/Resources/AppIcon/paeonia_app.icon). A flat AppIcon.appiconset PNG showed black in dark mode.",
  },
  {
    files: isDeveloperScenario,
    line: /^\s*(?:@preconcurrency\s+)?import\s+(?:ConvexMobile|Clerk\w*)\b/,
    message: "imports a live service. Developer scenarios run on fixtures, so drop ConvexMobile and Clerk.",
  },
  {
    files: isDeveloperScenario,
    // The fake StoreKit service must name StoreKit's Product to conform to PaeoniaStoreKitServicing.
    allow: ["ios/PaeoniaApp/App/DeveloperScenarios/DeveloperScenarioFixtures.swift"],
    line: /^\s*(?:@preconcurrency\s+)?import\s+StoreKit\b/,
    message: "imports StoreKit. Developer scenarios run on fixtures, so build them on the fake service in DeveloperScenarioFixtures.swift.",
  },
  {
    files: isIosSwift,
    allow: ["ios/PaeoniaApp/Features/Calls/CallStarter.swift", "ios/PaeoniaApp/App/DeveloperScenarios/"],
    line: /\.startCall\(video:/,
    code: true,
    message: "starts a call without CallStarter. Go through CallStarter.start, so the night question, rejoin, answering a ringing call and the already-in-a-call check apply.",
  },
  {
    files: (path) => !isHomepageCopy(path) && (path.endsWith(".xcstrings") || path.startsWith("marketing/src/")),
    // The legal pages describe the encrypted app.
    allow: [APP_STRINGS_FILE, TERMS_TEXT_FILE, "marketing/src/lib/i18n/dictionaries/legal.no.ts"],
    line: /\b(?:(?<!Paeonia is not )end[- ]to[- ]end|(?<!Paeonia er ikke )ende-til-ende|E2EE)/gi,
    message: "makes an encryption claim. Only the homepage, App Store listing, privacy policy, support page and terms describe encryption.",
  },
  {
    // The encrypted build has been in the App Store since 21 December 2026.
    files: (path) => path.startsWith("ios/app-store/metadata/"),
    line: /(?<!Everything you write, draw, photograph, or record for each other is |Alt dere skriver, tegner, tar bilde av eller spiller inn til hverandre, er )\b(?:end[- ]to[- ]end|ende-til-ende|E2EE)\b/gi,
    message: "claims encryption outside the listing's scoped sentence. Name the protected content and explain what the service can read, as the homepage does.",
  },
  {
    files: isHomepageCopy,
    line: /^(?![ \t]*(?:description: ['"](?:Everything you write, draw, photograph, or record for each other is |Alt dere skriver, tegner, tar bilde av eller spiller inn til hverandre, er )|question: ['"](?:How does |Hvordan fungerer ))).*\b(?:end[- ]to[- ]end|ende-til-ende|E2EE)\b/gi,
    message: "claims encryption outside the scoped homepage description or FAQ question. Name the protected content and explain what the service can read.",
  },
  {
    files: isHomepageCopy,
    line: /\b(?:at launch|will launch|launching soon|launch reminder|coming soon|lanseres|ved lansering|snart på App Store)\b/gi,
    message: "promotes a launch reminder. Link to Paeonia on the App Store.",
  },
  {
    files: (path) => path.endsWith(".xcstrings") || /^(ios\/app-store\/metadata|marketing\/src)\//.test(path),
    line: /\b(?:Paeonia (?:is end-to-end encrypted|er ende-til-ende-kryptert)|(?:everything|all data|alt|alle data) (?:is |er )?(?:end[- ]to[- ]end|ende-til-ende)|(?:unhackable|impossible to hack|umulig å hacke))\b/gi,
    message: "claims a security property for all of Paeonia. Scope this to tested encrypted content and explain metadata, support disclosures and older builds.",
  },
  {
    files: (path) => isIosSwift(path) || isEntitlements(path),
    line: /\bimport\s+GroupActivities\b|com\.apple\.developer\.group-session/,
    code: true,
    message: "adds SharePlay. Paeonia has no SharePlay, so remove GroupActivities and the group-session entitlement.",
  },
  {
    files: isEntitlements,
    line: /com\.apple\.developer\.screen-recording/,
    message: "adds the screen-recording entitlement, which makes provisioning fail. ScreenCaptureKit needs no entitlement on iOS.",
  },
  {
    files: isIosSwift,
    line: /\bRPSystemBroadcastPickerView\b/,
    code: true,
    message: "uses RPSystemBroadcastPickerView, which iOS 27 deprecates. Share screens with ScreenCaptureKit inside the app.",
  },
  {
    files: (path) => /^ios\/PaeoniaApp\/Features\/Games\/ExquisiteCorpse\/.*\.swift$/.test(path),
    line: /\battach\(to:|\blocalDrawingDidChange\b/,
    code: true,
    message: "attaches the canvas to WidgetLiveDrawing. The relay's stroke messages would carry the hidden part, so stream the strip messages (docs/games/exquisite-corpse.md).",
  },
  {
    files: isAppColorCode,
    allow: [PALETTE_FILE, COLORS_FILE],
    line: /\b(?:paeonia[A-Z]\w*|PaeoniaPalette\.\w+)\.(?:opacity|withAlphaComponent)\((?:[^()\n]|\([^()\n]*\))*?(?<![\w.])0?\.\d|\.paeoniaShade\(\.\w+\)\)*\.opacity\(\s*0?\.\d+\s*\)/,
    code: true,
    message:
      "dims a color with a literal opacity, which invents a shade. Pick a step of its scale with .paeoniaShade(_:) (PaeoniaShade in ios/PaeoniaShared/PaeoniaPalette.swift), or a role such as .paeoniaAccentWell. An animated amount multiplies a step: .paeoniaShade(.medium).opacity(progress).",
  },
  {
    files: isAppColorCode,
    line: /[Ss]hadow[^\n]*\.black\b|\.shadow\(\s*color:\s*(?:Color|UIColor)?\.black\b/,
    code: true,
    message: "casts a black shadow. Shadows pick up the plum around them, so use .paeoniaShadow with a .paeoniaShade(_:) step, or the glow of the tint the shadow belongs to.",
  },
  {
    files: isAppColorCode,
    allow: [
      COLORS_FILE,
      "ios/PaeoniaApp/Features/WidgetDrawing/",
      "ios/PaeoniaApp/Features/Games/ExquisiteCorpse/Screen/Components/ExquisiteCorpsePreviewDrawings.swift",
      "ios/PaeoniaApp/App/DeveloperScenarios/",
    ],
    line: /\.paeoniaInk(?:Petal|Pink|Green|Gold|Blue|Lavender)\b/,
    code: true,
    message: "uses a drawing ink outside drawing. Inks are pen colors. Use the role the color plays (.paeoniaCelebration, .paeoniaPartnerWaiting), or a PaeoniaPalette hue in an illustration.",
  },
];

const ownerOf = (path, allow = []) => allow.some((entry) => (entry.endsWith("/") ? path.startsWith(entry) : path === entry));
const LOCKFILES = new Set(["backend/package-lock.json", "bun.lock", "relay/package-lock.json", "scripts/render/bun.lock"]);
const BUILD_SYSTEM_FILES = /(^|\/)(Podfile(\.lock)?|Cartfile(\.resolved)?|project\.yml|Project\.swift|Package\.swift|pnpm-lock\.yaml|yarn\.lock|build\.gradle(\.kts)?|Makefile|package-lock\.json|bun\.lockb?)$|(^|\/)(\.?[Tt]uist)\//;
const LOCALIZATION_DIR = "ios/PaeoniaApp/Resources/Localization/";
const PBXPROJ_FILE = "ios/Paeonia.xcodeproj/project.pbxproj";
const DEVELOPER_SCENARIOS = allFiles.filter(isDeveloperScenario);
const appLanguages = new Set([
  appStrings.sourceLanguage,
  ...Object.values(appStrings.strings).flatMap((entry) => Object.keys(entry.localizations ?? {})),
  ...allFiles.flatMap((path) => path.startsWith(LOCALIZATION_DIR) ? path.slice(LOCALIZATION_DIR.length).match(/^([^/]+)\.lproj\//)?.slice(1) ?? [] : []),
]);
const vocabularyFile = (language) => `${LOCALIZATION_DIR}${language}.lproj/AppIntentVocabulary.plist`;
// Docs live in docs/<area>/<subject>.md. Beside code and assets only these names stand.
const DOC_PLACE = /^docs\/(features|games|ios|backend|marketing|privacy|release)\/(?!\1-)[a-z0-9]+(-[a-z0-9]+)*\.md$|^(TODO|NEXT)\.md$|(^|\/)(README|AGENTS|SOURCES)\.md$|^\.agents\/|^backend\/questions\//;
const docFiles = allFiles.filter((path) => path.endsWith(".md") && !path.startsWith("backend/questions/"));
const matchedFiles = LINE_RULES.map((rule) => allFiles.filter(rule.files));
load([...matchedFiles.flat(), ...docFiles, ...DEVELOPER_SCENARIOS, PBXPROJ_FILE, "ios/Modules.xcconfig", ...[...appLanguages].map(vocabularyFile).filter((path) => fileSet.has(path))]);

LINE_RULES.forEach((rule, index) => {
  if (!matchedFiles[index].length) {
    fail(`A LINE_RULES entry selects no files, so it checks nothing (it ${rule.message}) Point its \`files\` at where the code moved, or delete the rule.`);
  }
  const pattern = new RegExp(rule.line.source, rule.line.flags.replace(/[gm]/g, "") + "gm");
  for (const path of matchedFiles[index].filter((path) => !ownerOf(path, rule.allow))) {
    const text = read(path);
    let line = 1;
    let counted = 0;
    for (const match of text.matchAll(pattern)) {
      const start = text.lastIndexOf("\n", match.index) + 1;
      if (rule.code && /^\s*(\/\/|\/?\*)/.test(text.slice(start, match.index))) continue;
      for (let at = text.indexOf("\n", counted); at !== -1 && at < match.index; at = text.indexOf("\n", counted)) {
        line++;
        counted = at + 1;
      }
      fail(`${path}:${line} ${rule.message}`);
    }
  }
});

for (const path of allFiles) {
  if (BUILD_SYSTEM_FILES.test(path) && !LOCKFILES.has(path)) {
    fail(`${path} adds a build system or package manager. Ask the developer before adding one (AGENTS.md).`);
  }
  if (path === "ios/BuildNumber.xcconfig") {
    fail(`${path} is tracked. It is generated at build time, so keep it git-ignored. See scripts/generate-ios-build-number.sh.`);
  }
  if (path.endsWith(".md") && !DOC_PLACE.test(path)) {
    fail(`${path} is outside the docs layout. Move it to docs/<area>/<subject>.md, lowercase with dashes and without repeating the area, or keep only a README.md, AGENTS.md or SOURCES.md beside what it describes (README.md lists the areas; a new area joins DOC_PLACE).`);
  }
}

for (const path of DEVELOPER_SCENARIOS) {
  if (!read(path).startsWith("#if DEBUG\n")) fail(`${path} does not start with \`#if DEBUG\`. Developer scenarios never ship, so open the file with it.`);
}

for (const [key, entry] of Object.entries(appStrings.strings)) {
  const encryptionNotice = ["encryption.setup.message"];
  if (!encryptionNotice.includes(key) && Object.values(entry.localizations ?? {}).some(({ stringUnit }) =>
    /\b(?:end[- ]to[- ]end|ende-til-ende|E2EE)/i.test(stringUnit?.value ?? ""))) {
    fail(`${APP_STRINGS_FILE} makes a new encryption claim in ${key}. Review that screen against docs/backend/encryption-checks.md and add its key to encryptionNotice.`);
  }
  const placeholder = [key, ...Object.values(entry.localizations ?? {}).map((localization) => localization.stringUnit?.value ?? "")].find((text) =>
    /coming soon|kommer snart/i.test(text),
  );
  if (placeholder !== undefined) {
    fail(`${APP_STRINGS_FILE} says "${placeholder}" in ${key}. Ship no placeholder for an unfinished feature. Hide the feature until it works.`);
  }
}

for (const path of allFiles.filter((path) => path.startsWith("ios/PaeoniaApp/Resources/"))) {
  const asset = path.match(/\/Assets\.xcassets\/((?:[^/]+\/)*)([^/]+)\.imageset\/Contents\.json$/);
  if (asset && /GameHub/.test(asset[1] + asset[2]) && !/^GameHub[A-Z][A-Za-z0-9]+$/.test(asset[2])) {
    fail(`${path} names the asset "${asset[2]}". Name game hub art GameHub<Game><Thing> or GameHub<Thing>, such as GameHubPeonyBud.`);
  }
}

for (const language of appLanguages) {
  const file = vocabularyFile(language);
  const phrases = fileSet.has(file) && /<key>IntentPhrases<\/key>\s*<array>\s*<dict>[\s\S]*?<key>IntentExamples<\/key>\s*<array>\s*<string>/.test(read(file));
  if (!phrases) {
    fail(`${file} needs an IntentPhrases entry with example phrases. App Store Connect rejects an INStartCallIntent handler without them in every language (ITMS-90626).`);
  }
}

const pbxproj = read(PBXPROJ_FILE);
if ((pbxproj.match(/"EXCLUDED_ARCHS\[sdk=iphonesimulator\*\]" = x86_64;/g) ?? []).length < 2) {
  fail(`${PBXPROJ_FILE} must keep \`EXCLUDED_ARCHS[sdk=iphonesimulator*] = x86_64\` in both project build configurations. ConvexMobile has no x86_64 slice.`);
}
const convexBuildFiles = [...pbxproj.matchAll(/^\s*(\w+) \/\* ConvexMobile in Frameworks \*\/ = \{isa = PBXBuildFile/gm)].map((match) => match[1]);
const convexPhases = [...pbxproj.matchAll(/^\t\t(\w+) \/\* [^*]* \*\/ = \{\n\t\t\tisa = PBXFrameworksBuildPhase;[\s\S]*?\n\t\t\};/gm)]
  .filter((phase) => convexBuildFiles.some((id) => phase[0].includes(id)))
  .map((phase) => phase[1]);
const nativeTargets = [...pbxproj.matchAll(/^\t\t\w+ \/\* [^*]* \*\/ = \{\n\t\t\tisa = PBXNativeTarget;[\s\S]*?\n\t\t\};/gm)].map((match) => match[0]);
const convexTargets = nativeTargets.filter((target) => /ConvexMobile/.test(target) || convexPhases.some((id) => target.includes(id)));
if (!convexBuildFiles.length || !nativeTargets.length) {
  fail(`Could not find ConvexMobile or the native targets in ${PBXPROJ_FILE}.`);
} else if (convexTargets.length !== 1 || !/\n\t\t\tname = PaeoniaApp;/.test(convexTargets[0])) {
  fail(`${PBXPROJ_FILE} links ConvexMobile in a target other than PaeoniaApp. The widget and notification extensions stay HTTP-only, so link it only into the app target.`);
}

const MODULES_FILE = "ios/Modules.xcconfig";
const moduleSettings = new Map([...read(MODULES_FILE).replaceAll("\\\n", " ").matchAll(/^(PAEONIA_\w+) = (.*)$/gm)].map(([, name, value]) => [name, value.trim().split(/\s+/)]));
const swiftUnderIOS = allFiles.filter((path) => path.startsWith("ios/") && path.endsWith(".swift"));
const moduleOwner = new Map();
for (const [name, patterns] of moduleSettings) {
  if (!name.endsWith("_FILES") || name === "PAEONIA_MODULE_FILES") continue;
  if (name !== "PAEONIA_APP_ONLY_FILES" && !moduleSettings.get("PAEONIA_MODULE_FILES").includes(`$(${name})`)) {
    fail(`${MODULES_FILE} leaves ${name} out of PAEONIA_MODULE_FILES, so the app compiles those files a second time. Add $(${name}) there.`);
  }
  for (const pattern of patterns) {
    const matcher = new RegExp(`^ios/${pattern.replace(/[.+?^${}()|[\]\\]/g, "\\$&").replaceAll("*", "[^/]*")}$`);
    const matched = swiftUnderIOS.filter((path) => matcher.test(path));
    if (!matched.length) fail(`${MODULES_FILE} lists ${pattern} in ${name}, but no file matches it. Give the new path of the file you moved, or delete the line.`);
    for (const path of matched) {
      if (moduleOwner.has(path)) fail(`${path} is in both ${moduleOwner.get(path)} and ${name}. Keep it in one list of ${MODULES_FILE}.`);
      moduleOwner.set(path, name);
    }
  }
}
for (const path of swiftUnderIOS) {
  if (moduleSettings.get("PAEONIA_MODULE_FOLDERS").includes(posix.dirname(path).slice("ios/".length)) && !moduleOwner.has(path)) {
    fail(`${path} is in a module's folder, but no module compiles it. Add it to that module's list in ${MODULES_FILE}, or to PAEONIA_APP_ONLY_FILES there when it uses app strings, app images or types from the app (docs/ios/architecture.md).`);
  }
}

const dirSet = new Set();
const knownNames = new Set();
for (const path of allFiles) {
  const parts = path.split("/");
  parts.forEach((part, index) => {
    if (index < parts.length - 1) dirSet.add(parts.slice(0, index + 1).join("/"));
    knownNames.add(part.split(".")[0]);
  });
}
// Apple's system process names, which the docs quote from logs, and outside services' error codes.
const SYSTEM_NAMES = new Set(["InCallService", "InvalidPart"]);
const LOOSE_BASES = ["", "ios/PaeoniaApp/", "backend/convex/"];
const exists = (path, bases) => bases.some((prefix) => fileSet.has(prefix + path) || dirSet.has(prefix + path.replace(/\/$/, "")));
// Docs may name local files git ignores, such as `.env` files and renders.
const ignored = (path) => spawnSync("git", ["check-ignore", "-q", "--no-index", path], { cwd: root }).status === 0;
const identifiers = new Map();
for (const doc of docFiles) {
  const folder = doc.replace(/[^/]*$/, "");
  const bases = [...LOOSE_BASES, folder];
  let fenced = false;
  read(doc)
    .split("\n")
    .forEach((text, index) => {
      if (/^\s*```/.test(text)) fenced = !fenced;
      if (fenced) return;
      for (const [, target] of text.replace(/`[^`]*`/g, "").matchAll(/\]\(([^)\s]+)\)/g)) {
        const path = posix.normalize((target.startsWith("/") ? "" : folder) + target.replace(/^\//, "").replace(/#.*$/, ""));
        if (/^[a-z]+:|^#/.test(target) || path.startsWith("../") || exists(path, [""])) continue;
        fail(`${doc}:${index + 1} links to \`${target}\`, which does not exist. Fix the link, or point it at the file the doc moved to.`);
      }
      for (const [, token] of text.matchAll(/`([^`\s]+)`/g)) {
        if (token.includes("/")) {
          const path = token.replace(/^\.\//, "").replace(/[:#].*$/, "");
          if (/[*<>{}$~|()[\]=,\\]|\.\.\.|^\/|:\/\//.test(path) || !exists(path.split("/")[0], bases)) continue;
          if (!exists(path, bases) && !ignored(path)) fail(`${doc}:${index + 1} points at \`${token}\`, which does not exist. Fix the path or drop the reference.`);
        } else if (/^[A-Z][A-Za-z0-9]*$/.test(token) && /[a-z]/.test(token) && (token.match(/[A-Z]/g) ?? []).length >= 2 && !knownNames.has(token) && !SYSTEM_NAMES.has(token) && !/^NS[A-Z]/.test(token)) {
          identifiers.set(token, [...(identifiers.get(token) ?? []), `${doc}:${index + 1}`]);
        }
      }
    });
}
if (identifiers.size) {
  const found = spawnSync(
    "git",
    ["grep", "-I", "-h", "-o", "-w", "-F", "-f", "-", ...(staged ? ["--cached"] : []), "--", "scripts", ...["swift", "ts", "mjs", "js", "py", "sh", "svelte", "pbxproj", "xcconfig", "plist", "entitlements", "xcscheme", "xcstrings", "yml"].map((extension) => `*.${extension}`)],
    { cwd: root, encoding: "utf8", input: [...identifiers.keys()].join("\n") + "\n", maxBuffer: 1 << 28 },
  );
  const used = new Set(found.stdout.split("\n"));
  for (const [token, places] of identifiers) {
    if (!used.has(token)) for (const place of places) fail(`${place} names \`${token}\`, which no code uses. Rename it to the current symbol or drop it.`);
  }
}

// The launch screen and the widget can't read Swift, so their asset catalogs copy the plum background.
const plumHex = read(PALETTE_FILE).match(/static let plum = Color\(paeoniaHex: 0x([0-9A-F_]+)\)/)?.[1]?.replaceAll("_", "");
const plumCopies = ["ios/PaeoniaApp/Resources/Assets.xcassets/LaunchBackground.colorset/Contents.json", "ios/PaeoniaWidget/Assets.xcassets/WidgetBackground.colorset/Contents.json"];
load(plumCopies);
if (!plumHex) fail(`${PALETTE_FILE}: could not find \`static let plum = Color(paeoniaHex: 0x…)\`.`);
for (const path of plumHex ? plumCopies : []) {
  const copies = JSON.parse(read(path)).colors.map(({ color: { components: c } }) => [c.red, c.green, c.blue].map((part) => part.replace(/^0x/i, "").toUpperCase()).join(""));
  if (copies.some((hex) => hex !== plumHex)) fail(`${path} is #${copies.join(", #")}, but PaeoniaPalette.plum is #${plumHex}. Set the color set to the plum in ${PALETTE_FILE}.`);
}

// Search runs on the phone only, so what a person types never reaches the server, a log or an
// analytics event. Nothing under Search may reach the network. The history from before the phone's
// copies comes from Services/History, which is told where to start reading and not what is searched for.
const SEARCH_NETWORK = /\b(PaeoniaConvexClient|LiveQueryService|URLSession|PaeoniaAnalytics)\b|\.(query|mutation|action)\(\s*"/;
for (const path of appSwift.filter((path) => path.startsWith("ios/PaeoniaApp/Features/Search/") || path === "ios/PaeoniaApp/App/MainTabView+Search.swift")) {
  read(path)
    .split("\n")
    .forEach((line, index) => {
      if (SEARCH_NETWORK.test(line)) {
        fail(`${path}:${index + 1} reaches the network or analytics from Search. Search only reads what it is handed (SearchLocalContentLoader, OlderHistory), so what a person types never leaves the phone.`);
      }
    });
}

// The App Store and the app link to these URLs (docs/marketing/app-contract.md).
const MARKETING_ROUTES = [
  ...["privacy", "terms", "support", "accessibility"].map((name) => `marketing/src/routes/[locale=locale]/${name}/+page.svelte`),
  "marketing/src/routes/join/+page.svelte",
  "marketing/static/.well-known/apple-app-site-association",
];
for (const path of MARKETING_ROUTES) {
  if (!fileSet.has(path)) fail(`${path} is missing. The App Store and the app link to this URL, so restore it. See docs/marketing/app-contract.md.`);
}

const docMentions = spawnSync(
  "git",
  ["grep", "-I", "-n", "-o", ...(staged ? ["--cached"] : []), "-E", "(^|[^A-Za-z0-9_./-])(backend/)?docs/[A-Za-z0-9_./-]+\\.md", "--", ".", ":!*.md"],
  { cwd: root, encoding: "utf8", maxBuffer: 1 << 28 },
);
if (docMentions.status > 1) fail(`git grep for doc paths failed: ${docMentions.stderr}`);
for (const [, place, path] of docMentions.stdout.matchAll(/^([^:]+:\d+):[^A-Za-z0-9_./-]?(.+)$/gm)) {
  if (!fileSet.has(path)) fail(`${place} points at ${path}, which does not exist. Fix the path, or point it at the file the doc moved to.`);
}

if (failures.length) {
  for (const message of failures) console.error(`check-repo-rules: ${message}`);
  process.exit(1);
}
console.log("check-repo-rules: ok");
