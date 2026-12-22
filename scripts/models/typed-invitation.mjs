#!/usr/bin/env node
// Model check of the typed invitation (ProVerif). The promises it checks, the Swift and Rust each line
// stands for and what it leaves out are in .agents/skills/typed-invitation-model/SKILL.md.

import { spawn, spawnSync } from "node:child_process";
import { mkdtempSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { availableParallelism, tmpdir, totalmem } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const LIBRARY = "typed-invitation.pvl";
const MAIN = "typed-invitation.pv";
const WEAK = "typed-invitation-weak.pv";
// The slowest run takes about eight minutes on depressed-louis. One that passes this has stopped converging.
const LIMIT_SECONDS = 1200;

/** Each query, the file that asks it and how ProVerif's RESULT line names it (see `named`). */
const QUERIES = {
  offlineSafe: { file: WEAK, result: "weak secret" },
  joinerVerified: { file: MAIN, result: "inj JoinerVerified" },
  inviterVerified: { file: MAIN, result: "inj InviterVerified" },
  joinerConfirmsSecond: { file: MAIN, result: "inj JoinerConfirmed" },
  inviterAccepted: { file: MAIN, result: "inj InviterAccepted" },
  joinerCredentialSecret: { file: MAIN, result: "JoinerVerified attacker cred" },
  inviterCredentialSecret: { file: MAIN, result: "InviterVerified attacker cred" },
  joinerKeySecret: { file: MAIN, result: "JoinerProposed attacker k" },
  inviterKeySecret: { file: MAIN, result: "InviterAccepted attacker k" },
  // Sanity. ProVerif must find a trace: an honest pair finishes without the row leaking.
  pairVerifies: { file: MAIN, result: "InviterVerified", reachable: true },
  pairAgreesOnAKey: { file: MAIN, result: "InviterAccepted", reachable: true },
};

const dropFromContext = (field) => [`    ${field},\n`, ""];
const agreement = ["joinerVerified", "inviterVerified", "joinerConfirmsSecond"];

/**
 * Each variant is the current protocol with one guard taken out, as [find, replace] edits to the
 * library, and the queries ProVerif must then answer with an attack. A variant that stops breaking
 * one means the model lost the power to see that bug.
 *
 * A variant with `unseen` must break nothing and still let an honest pair finish. Its guard is
 * backed by another, or the model is blind to what it prevents, and the skill says which. One that
 * starts breaking a query means the model gained sight: move it to the variants that break. Its
 * `unproved` queries must come back "cannot be proved": no proof and no attack.
 */
const VARIANTS = {
  current: { edits: [], breaks: [] },
  // TypedInvitationExchange.context without one field. The two phones then finish with different views.
  "context-without-deployment": { edits: [dropFromContext("origin")], breaks: agreement },
  "context-without-invitation": { edits: [dropFromContext("invite")], breaks: agreement },
  "context-without-slot": { edits: [dropFromContext("slot")], breaks: agreement },
  "context-without-expiry": { edits: [dropFromContext("expires")], breaks: agreement },
  "context-without-couple": { edits: [dropFromContext("couple")], breaks: agreement },
  "context-without-joiner-account": { edits: [dropFromContext("joiner")], breaks: agreement },
  "context-without-joiner-device": { edits: [dropFromContext("joinerDevice")], breaks: agreement },
  "context-without-inviter-account": { edits: [dropFromContext("inviter")], breaks: agreement },
  "context-without-inviter-device": {
    edits: [["    inviter,\n    inviterDevice)).", "    inviter))."]],
    breaks: agreement,
  },
  // Each phone in turn trusts the exchange without checking the other's tag. The joiner's variant also
  // stops at JoinerVerified: with the proposal after it, ProVerif does not finish in 20 minutes. Cutting
  // what follows the events keeps every attack on them.
  "joiner-skips-the-tag-check": {
    edits: [
      ["    if tagI = inviterTag(key, Yb) then (", "    if tagI = tagI then ("],
      [
        `      event JoinerVerified(row, v, sid, Ya, Yb, cred);
      (* RelationshipEpoch.makeProposal: a fresh relationship key, sealed to both accounts. *)
      new epochID: bitstring;
      new k: bitstring;
      new n1: bitstring;
      new n2: bitstring;
      let epoch = epochContext(couple, epochID, id, aid, iAid, did) in
      let creatorSeal = seal(k, apk(accountAgreement), accountAgreement, (epoch, toCreator), n1) in
      let recipientSeal = seal(k, iAgreement, accountAgreement, (epoch, toRecipient), n2) in
      let challenge = (epoch, sha256(account), sha256(inviter), creatorSeal, recipientSeal) in
      let joinProof = inviteProof(cred, invite, locator, expires, inviter, challenge) in
      event JoinerProposed(row, v, challenge, k);
      out(c, sign((challenge, joinProof), deviceSigning))
`,
        "      event JoinerVerified(row, v, sid, Ya, Yb, cred)\n",
      ],
    ],
    breaks: ["joinerVerified", "joinerConfirmsSecond"],
  },
  "inviter-skips-the-tag-check": {
    edits: [["      if tagJ = joinerTag(key, sid, Ya) then (", "      if tagJ = tagJ then ("]],
    breaks: ["inviterVerified"],
  },
  // The joiner sends its confirmation before it has checked the inviter's.
  "joiner-confirms-first": {
    edits: [
      [
        `    if tagI = inviterTag(key, Yb) then (
      event JoinerConfirmed(row, v, sid, Ya, Yb);
      out(c, sign(frame(couple, invite, slot, did, stepConfirmation, joinerTag(key, sid, Ya)), deviceSigning));
`,
        `    event JoinerConfirmed(row, v, sid, Ya, Yb);
    out(c, sign(frame(couple, invite, slot, did, stepConfirmation, joinerTag(key, sid, Ya)), deviceSigning));
    if tagI = inviterTag(key, Yb) then (
`,
      ],
    ],
    breaks: ["joinerConfirmsSecond"],
  },
  // The lookup carries the secret row, or a hash of it that a guess can be tested against.
  "secret-row-in-the-lookup": {
    edits: [["  out(c, locator);", "  out(c, (locator, row));"]],
    breaks: ["offlineSafe", ...agreement],
  },
  "hash-of-the-secret-row-in-the-lookup": {
    edits: [["  out(c, locator);", "  out(c, (locator, sha256(row)));"]],
    breaks: ["offlineSafe"],
  },
  // A phone sends the generator itself, with no scalar. These two show that the offline-guess query
  // reaches the packets of each role, and not only the lookup.
  "inviter-packet-is-the-generator": {
    edits: [["    let Yb = inviterPower(h2c(row, ctx, sid), yb) in\n", "    let Yb = h2c(row, ctx, sid) in\n"]],
    breaks: ["offlineSafe"],
  },
  "joiner-packet-is-the-generator": {
    edits: [["  let Ya = joinerPower(h2c(row, ctx, sid), ya) in\n", "  let Ya = h2c(row, ctx, sid) in\n"]],
    breaks: ["offlineSafe"],
  },
  // Neither the bridge nor pake-cpace refuses the all-zero point, so the shared key is one anyone knows.
  // The inviter's line is indented further, so it goes first and the joiner's then matches once.
  "identity-point-accepted": {
    edits: [
      ["    if K <> identity then (\n", "    if K = K then (\n"],
      ["  if K <> identity then (\n", "  if K = K then (\n"],
    ],
    breaks: agreement,
  },
  // Both tags authenticate the same bytes, so the inviter's own tag confirms itself when reflected.
  "tags-not-tied-to-a-direction": {
    edits: [
      ["hmac(macKey(key), (session, packetJ)).", "hmac(macKey(key), noPacket)."],
      ["hmac(macKey(key), encoded(packetI)).", "hmac(macKey(key), noPacket)."],
    ],
    breaks: ["inviterVerified"],
  },
  // The proof no longer covers the proposal and the inviter no longer checks who signed it.
  "proposal-bound-by-nothing": {
    edits: [
      ["  hmac(cred, (join1, invite, locator, expires, commitment(cred, invite, locator, expires, inviter), challenge)).",
       "  hmac(cred, (join1, invite, locator, expires, commitment(cred, invite, locator, expires, inviter)))."],
      ["        if signed(signature, sSigning) = (challenge, joinProof) then\n", ""],
    ],
    breaks: ["inviterAccepted"],
  },
  // Backed by another guard: the proof covers the proposal, so its signature adds nothing these queries see.
  "proposal-signature-unchecked": {
    edits: [["        if signed(signature, sSigning) = (challenge, joinProof) then\n", ""]],
    breaks: [],
    unseen: true,
  },
  // Backed by another guard: both phones hash the same device keys into the context, certified or not.
  "certificates-unchecked": {
    edits: [
      ["    if signed(jCertificate, jSigning) = joinerDevice then\n", ""],
      ["  if signed(iCertificate, iSigning) = inviterDevice then\n", ""],
      ["        if signed(sCertificate, jSigning) = deviceTranscript(jID, jAid, sDid, sSigning) then\n", ""],
    ],
    breaks: [],
    unseen: true,
  },
  // Blind: the shared point already names both scalars here, which a real group does not promise.
  // ProVerif loses its proof of inviterVerified and finds no attack to put in its place.
  "key-without-the-packets": {
    edits: [
      ["      let key = isk(sid, K, Ya, Yb) in\n", "      let key = isk(sid, K, identity, identity) in\n"],
      ["    let key = isk(sid, K, Ya, Yb) in\n", "    let key = isk(sid, K, identity, identity) in\n"],
    ],
    breaks: [],
    unseen: true,
    unproved: ["inviterVerified"],
  },
};

const sources = Object.fromEntries([LIBRARY, MAIN, WEAK].map((name) => [name, readFileSync(join(here, name), "utf8")]));

function library(name) {
  let text = sources[LIBRARY];
  for (const [find, replace] of VARIANTS[name].edits) {
    const count = text.split(find).length - 1;
    if (count !== 1) {
      throw new Error(`${name}: expected one match for ${JSON.stringify(find)} in ${LIBRARY}, found ${count}. Update the variant.`);
    }
    text = text.replace(find, replace);
  }
  return text;
}

/** "inj JoinerVerified", "JoinerProposed attacker k", "InviterVerified" or "weak secret" for a RESULT line. */
function named(line) {
  if (line.startsWith("RESULT Weak secret")) return "weak secret";
  const premise = line.slice("RESULT ".length).split(" ==> ")[0];
  const event = /event\((\w+)\(/.exec(premise)?.[1];
  const secret = /attacker\(([A-Za-z]+)/.exec(premise)?.[1];
  return `${premise.includes("inj-event(") ? "inj " : ""}${event}${secret ? ` attacker ${secret}` : ""}`;
}

/** One verdict per query in the file: "true", "false" (ProVerif found a trace), "unproved" or "missing". */
function verdicts(file, output) {
  // ProVerif adds a line in brackets about the non-injective form of a failed injective query.
  const lines = output.split("\n").filter((line) => line.startsWith("RESULT ") && !line.startsWith("RESULT ("));
  const found = {};
  for (const [label, query] of Object.entries(QUERIES)) {
    if (query.file !== file) continue;
    const line = lines.find((candidate) => named(candidate) === query.result);
    if (!line) found[label] = "missing";
    else if (line.endsWith(" is true.")) found[label] = "true";
    else if (line.endsWith(" is false.")) found[label] = "false";
    else found[label] = "unproved";
  }
  return found;
}

function prove(directory, file) {
  return new Promise((resolve) => {
    const started = Date.now();
    const child = spawn("proverif", ["-lib", join(directory, LIBRARY), join(directory, file)]);
    const timer = setTimeout(() => child.kill("SIGKILL"), LIMIT_SECONDS * 1000);
    let output = "";
    child.stdout.on("data", (chunk) => (output += chunk));
    child.stderr.on("data", (chunk) => (output += chunk));
    child.on("error", (error) => resolve({ file, output: String(error), seconds: 0, failed: true }));
    child.on("close", (code) => {
      clearTimeout(timer);
      writeFileSync(join(directory, `${file}.log`), output);
      resolve({ file, output, seconds: (Date.now() - started) / 1000, failed: code !== 0 });
    });
  });
}

const args = process.argv.slice(2);
const everyQuery = args.includes("--every-query");
const only = args.find((arg) => !arg.startsWith("--"));
if (only && !VARIANTS[only]) {
  console.error(`No variant named ${only}. Variants: ${Object.keys(VARIANTS).join(", ")}`);
  process.exit(2);
}
if (spawnSync("proverif", ["-help"]).error) {
  console.error("proverif is not on PATH. The typed-invitation-model skill says how it is built.");
  process.exit(2);
}

const root = mkdtempSync(join(tmpdir(), "typed-invitation-model-"));
const names = Object.keys(VARIANTS).filter((name) => !only || name === only);
const jobs = [];
for (const name of names) {
  const directory = join(root, name);
  mkdirSync(directory);
  writeFileSync(join(directory, LIBRARY), library(name));
  // A broken variant only needs the files that hold a query it must break.
  const wanted = name === "current" || everyQuery || VARIANTS[name].unseen ? Object.keys(QUERIES) : VARIANTS[name].breaks;
  for (const file of new Set(wanted.map((label) => QUERIES[label].file))) {
    writeFileSync(join(directory, file), sources[file]);
    jobs.push({ name, directory, file });
  }
}

// The largest ProVerif process takes about 2 GB, so leave half the memory to everything else.
const workers = Math.max(1, Math.min(availableParallelism(), Math.floor(totalmem() / 4 / 1024 ** 3)));
const runs = [];
const worker = async () => {
  for (let job = jobs.shift(); job; job = jobs.shift()) runs.push({ ...job, ...(await prove(job.directory, job.file)) });
};
await Promise.all(Array.from({ length: workers }, worker));

let failed = false;
for (const name of names) {
  const mine = runs.filter((run) => run.name === name);
  const found = Object.assign({}, ...mine.map((run) => verdicts(run.file, run.output)));
  const problems = mine
    .filter((run) => run.failed)
    .map((run) => `${run.file} did not finish within ${LIMIT_SECONDS} s or stopped with an error`);
  for (const [label, verdict] of Object.entries(found)) {
    if (QUERIES[label].reachable) {
      const mustFinish = name === "current" || VARIANTS[name].unseen;
      if (mustFinish && verdict !== "false") problems.push(`${label}: no honest run reaches it (${verdict})`);
    } else if (VARIANTS[name].breaks.includes(label)) {
      if (verdict !== "false") problems.push(`${label}: expected an attack, got ${verdict}`);
    } else if (name === "current" && verdict !== "true") {
      problems.push(`${label}: ${verdict}`);
    } else if (VARIANTS[name].unproved?.includes(label)) {
      if (verdict !== "unproved") problems.push(`${label}: recorded as neither proved nor attacked, got ${verdict}`);
    } else if (VARIANTS[name].unseen && verdict !== "true") {
      problems.push(`${label}: recorded as unseen, got ${verdict}. If it is false, the model now sees this guard: list the query in breaks`);
    }
  }
  const proved = Object.keys(found).filter((label) => !QUERIES[label].reachable);
  const broken = proved.filter((label) => found[label] === "false");
  const holds = proved.filter((label) => found[label] === "true");
  const honest = Object.keys(found).filter((label) => QUERIES[label].reachable && found[label] === "false");
  const summary =
    name === "current" || VARIANTS[name].unseen
      ? `${holds.length} of ${proved.length} queries hold, ${honest.length} honest runs found`
      : `breaks ${broken.join(", ")}`;
  const seconds = Math.round(Math.max(0, ...mine.map((run) => run.seconds)));
  failed ||= problems.length > 0;
  console.log(`${problems.length ? "FAIL" : "ok  "} ${name}: ${summary} (${seconds} s)`);
  for (const problem of problems) console.log(`       ${problem}`);
  if (only || everyQuery || problems.length) {
    for (const [label, verdict] of Object.entries(found)) console.log(`       ${label}: ${verdict}`);
  }
}
if (failed || only) console.log(`ProVerif's output, with each attack trace: ${root}`);
else rmSync(root, { recursive: true, force: true });
process.exit(failed ? 1 : 0);
