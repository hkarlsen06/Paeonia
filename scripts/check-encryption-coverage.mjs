#!/usr/bin/env bun
// Run scripts/ensure-deps backend && bun scripts/check-encryption-coverage.mjs [--inputs].
// This checks classification and routing. Behavioral tests still have to prove secrecy,
// authorization, tamper handling, retention and the contents of exports.
import { spawnSync } from "node:child_process";
import { readFileSync, readdirSync } from "node:fs";
import { createRequire } from "node:module";
import { fileURLToPath } from "node:url";

// Convex modules use extensionless TypeScript imports. Use the repository's
// Bun resolver for those imports even when launched from a Node script.
if (!process.versions.bun) {
  const result = spawnSync("bun", [fileURLToPath(import.meta.url), ...process.argv.slice(2)], { stdio: "inherit" });
  if (result.error) throw result.error;
  process.exit(result.status ?? 1);
}

const { default: schema } = await import("../backend/convex/schema.ts");
const { TABLE_EXPORTS, isExportableMedia, mediaFilePath, shapeRow } = await import("../backend/convex/lib/dataExportRegistry.ts");
const { roomNames } = await import("../relay/src/ticket.ts");
const { default: http } = await import("../backend/convex/http.ts");

const inventory = JSON.parse(readFileSync(new URL("./encryption-coverage.json", import.meta.url), "utf8"));
const failures = [];

// Classify the content, even if it is currently carried by a legacy plaintext field.
// personal is owner-only, gated needs a release decision, asset inherits its parent's
// audience, shared is for a verified pair. Derived copies must be sealed or redacted.
// Only operational metadata and necessary schedules, separately disclosed support data,
// public catalogues and synthetic fixtures are intended to be readable. Server secrets
// (e.g. push tokens) and wrapped recovery keys stay out of the readable download.
// "owner" is operational data for a single account or its internal state,
// distinct from owner-encrypted personal content. No class permits a raw key.
const classes = new Set([
  "personal", "shared", "gated", "asset", "wrapped", "derived", "metadata", "schedule", "support", "secret", "catalog", "fixture",
  "personal/shared", "personal/gated", "owner",
]);
// Proofs authenticate a request, authorization or deliberately opened game commitment.
// A legacy import page can contain several audiences. The source registry
// below binds each replacement kind to its independently reviewed audience.
const inputClasses = new Set([...classes, "proof", "import"]);
const protectedClasses = ["personal", "shared", "gated", "asset", "wrapped", "personal/shared", "personal/gated"];

// A signature required for rotation cannot silently become a field of another
// recovery method. Retain the kind of each object in a tagged input union.
function kinds(validator) {
  if (validator?.type === "union") return validator.value.flatMap(kinds);
  if (validator?.type === "literal" && typeof validator.value === "string") return [encodeURIComponent(validator.value)];
  return [];
}

// Read Convex's actual validators, including spread tables, imported objects and unions.
// Bare names are strings, ? marks an optional key, [] an array, {} a record value,
// and [kind] identifies one branch of a discriminated input union.
function leaves(validator, includeLiterals = false) {
  const paths = new Map();
  function walk({ type, value, values, tableName }, path, branch = "") {
    switch (type) {
      case "object":
        if (path && Object.keys(value).length === 0) break;
        for (const [name, field] of Object.entries(value)) {
          const owner = branch && name !== "kind" ? `${path}[${branch}]` : path;
          walk(field.fieldType, `${owner ? owner + "." : ""}${name}${field.optional ? "?" : ""}`);
        }
        return;
      case "union":
        for (const member of value) {
          const tag = includeLiterals && member.type === "object" ? kinds(member.value.kind?.fieldType) : [];
          walk(member, path, tag.sort().join(","));
        }
        return;
      case "array": return walk(value, path + "[]");
      case "record": return walk(values.fieldType, path + "{}");
    }
    if (!paths.has(path)) paths.set(path, { types: new Set(), options: new Set() });
    const { types, options } = paths.get(path);
    if (includeLiterals && type === "literal") {
      options.add(typeof value === "string" ? encodeURIComponent(value) : `:${JSON.stringify(value)}`);
    } else {
      types.add(type === "id" ? `id(${tableName})` : type);
    }
  }
  walk(validator, "");
  return Array.from(paths, ([path, { types, options }]) => {
    if (options.size) types.add(`literal(${[...options].sort().join(",")})`);
    const kind = [...types].sort().join("|");
    return kind === "string" ? path : `${path}:${kind}`;
  });
}

function exportRoute(spec) {
  let route;
  switch (spec.kind) {
    case "excluded": return "excluded";
    case "own": route = `own:${spec.field}`; break;
    case "couple": route = spec.author ? `yours:${spec.author}` : "shared"; break;
    case "child": route = `child:${spec.parent}.${spec.parentKey}=${spec.field}`; break;
    default: throw new Error(`Unknown export kind ${spec.kind}`);
  }
  if (spec.referencedBy) route += ` via:${spec.referencedBy.table}.${spec.referencedBy.field}`;
  if (spec.select) route += " select";
  if (spec.hide?.length) route += ` hide:${[...spec.hide].sort().join(",")}`;
  return route;
}

function compare(label, expected, actual) {
  const known = new Set(expected);
  if (known.size !== expected.length) failures.push(`${label} appears more than once in the inventory`);
  const current = new Set(actual);
  if (Array.isArray(actual) && current.size !== actual.length) failures.push(`${label} appears more than once`);
  for (const name of current) if (!known.has(name)) failures.push(`${label} needs classification: ${name}`);
  for (const name of known) if (!current.has(name)) failures.push(`${label} is stale: ${name}`);
}

function classify(label, groups, fields, allowed = classes) {
  for (const [group, paths] of Object.entries(groups)) {
    if (!allowed.has(group) || !Array.isArray(paths) || paths.some(path => typeof path !== "string")) {
      failures.push(`${label} has an invalid field group: ${group}`);
    }
  }
  if (fields) compare(label, Object.values(groups).flat(), fields);
}

const entries = Object.values(inventory.tables).flatMap(Object.entries);
const tables = new Map(entries);
compare("Table", entries.map(([table]) => table), Object.keys(schema.tables));
compare("Export registry entry", Object.keys(TABLE_EXPORTS), Object.keys(schema.tables));

let fieldCount = 0;
const search = [];
for (const [table, definition] of Object.entries(schema.tables)) {
  const spec = TABLE_EXPORTS[table];
  const { export: route, ...groups } = tables.get(table) ?? {};
  if (spec && route !== exportRoute(spec)) failures.push(`${table} export now uses ${exportRoute(spec)}`);
  // Adding an installation route or approval scope changes the trust contract
  // even when the name and primitive type of every column stay the same.
  const trust = table.startsWith("encryption_");
  const fields = new Set(leaves(definition.validator.json, trust));
  if (definition.stagedValidator) {
    for (const field of leaves(definition.stagedValidator.json, trust)) fields.add(field);
  }
  classify(table, groups, fields);
  fieldCount += fields.size;
  const protectedFields = protectedClasses.flatMap(group => groups[group] ?? [])
    .map(field => field.split(":")[0].replaceAll("?", ""));
  const fullText = [...definition.searchIndexes, ...definition.stagedSearchIndexes];
  const vectors = [...definition.vectorIndexes, ...definition.stagedVectorIndexes];
  for (const index of fullText) search.push(`${table}.${index.searchField}`);
  for (const index of vectors) search.push(`${table}.${index.vectorField}:vector`);
  const fieldsIndexed = [
    ...[...definition.indexes, ...definition.stagedDbIndexes].flatMap(index => index.fields),
    ...[...fullText, ...vectors].flatMap(index => index.filterFields ?? []),
  ];
  for (const field of fieldsIndexed) {
    if (protectedFields.some(path => path === field || [".", "[]", "{}"].some(suffix => path.startsWith(field + suffix)))) {
      failures.push(`${table}.${field} contains protected content. Index an opaque identifier instead.`);
    }
  }

  // Exercise the actual projection, including global redactions outside spec.hide.
  if (spec && spec.kind !== "excluded") {
    const restricted = [...(groups.secret ?? []), ...(groups.wrapped ?? [])].map(field => field.match(/^\w+/)[0]);
    if (groups.owner && !(spec.kind === "own" || (spec.kind === "couple" && spec.author))) {
      restricted.push(...groups.owner.map(field => field.match(/^\w+/)[0]));
    }
    for (const name of new Set([...restricted, ...(spec.hide ?? [])])) {
      const row = shapeRow(spec, { [name]: "sensitive-value" }, "requester");
      if (JSON.stringify(row).includes("sensitive-value")) failures.push(`${table} exposes ${name} in Download my data`);
    }
  }
}
compare("Search index", inventory.search, search);

const purposes = schema.tables.media_assets.validator.fields.upload_purpose.members.map((m) => m.value);
compare("Upload purpose", Object.keys(inventory.uploads), purposes);
for (const purpose of purposes) {
  const expected = inventory.uploads[purpose];
  if (!expected) continue;
  const asset = {
    id: "asset", created_at: "2026-01-01", storage_path: "asset.bin", media_type: "image", upload_purpose: purpose,
    bucket: purpose === "report_snapshot" ? "report-snapshots" : "couple-media",
    upload_status: "finalized", storage_id: "file", storage_delete_status: "none", moderation_status: "visible",
  };
  const folder = isExportableMedia(asset) ? mediaFilePath(asset).split("/")[1] : "excluded";
  if (folder !== expected.folder) failures.push(`${purpose} media export now uses ${folder}`);
  if (!["personal", "personal/shared", "shared", "gated", "support"].includes(expected.scope)) {
    failures.push(`${purpose} needs a media audience`);
  }
}
const rooms = roomNames("pair").map((name) => name === "pair" ? "canvas" : name.slice("pair:".length));
compare("Relay room", Object.values(inventory.relay).flat(), rooms);

// Inspect actual public registrations. Review even a no-argument operation, a
// query becoming a mutation or a new literal in a recovery authorization.
const convex = new URL("../backend/convex/", import.meta.url);
const freeform = [];
const operations = [];
const deviceReaders = [];
const handlers = new Map();
let inputCount = 0;
for (const file of readdirSync(convex, { recursive: true }).sort()) {
  // Convex skips config, test and helper basenames containing multiple dots.
  if (file.startsWith("_generated/") || file.includes(" ")) continue;
  if (!/^(?![.#])[^.]+\.(?:[cm]?[jt]s|[jt]sx)$/.test(file.split("/").at(-1))) continue;
  const module = await import(new URL(file, convex));
  for (const [name, fn] of Object.entries(module)) {
    const endpoint = `${file.slice(0, file.lastIndexOf("."))}.${name}`;
    if (fn?.isHttp === true) handlers.set(fn, endpoint);
    if (fn?.isPublic !== true) continue;
    operations.push(endpoint);
    const kind = fn.isQuery ? "query" : fn.isMutation ? "mutation" : fn.isAction ? "action" : null;
    const { kind: expected, ...groups } = inventory.operations[endpoint] ?? {};
    if (kind === null || (expected !== kind && endpoint in inventory.operations)) {
      failures.push(`${endpoint} operation type is now ${kind ?? "unknown"}`);
    }
    const args = leaves(JSON.parse(fn.exportArgs()), true);
    if (args.includes("p_reader?")) {
      const route = endpoint.replace(".", ":");
      deviceReaders.push(route);
      const source = readFileSync(new URL(file, convex), "utf8");
      const builder = kind === "query" ? "readerQuery" : "readerMutation";
      if (!source.includes(`export const ${name} = ${builder}("${route}", {`)) {
        failures.push(`${endpoint} must check the active installation for its own route`);
      }
    }
    classify(endpoint, groups, args, inputClasses);
    inputCount += args.length;
    if (process.argv.includes("--inputs")) console.log(endpoint, args.join(" "));
    for (const field of args) if (/[:|]any\b/.test(field)) freeform.push(`${endpoint}.${field}`);
  }
}
compare("Public operation", Object.keys(inventory.operations), operations);
const swift = new URL("../ios/PaeoniaShared/Encryption/PaeoniaEncryption.swift", import.meta.url);
const readerBlock = readFileSync(swift, "utf8").match(/static let readerRoutes: Set<String> = \[([\s\S]*?)\n    \]/)?.[1] ?? "";
const signedReads = [...readerBlock.matchAll(/"([A-Za-z]+:[a-z_]+)"/g)].map((m) => m[1]);
compare("Device reader routes", signedReads, deviceReaders);
// Nested keys of v.any() are a manual inventory of accepted input on
// protected accounts. Convex only publishes the outer validators.
compare("Public v.any() input", Object.keys(inventory.freeform), freeform);
for (const [field, groups] of Object.entries(inventory.freeform)) classify(field, groups, null, inputClasses);

// For boundaries with no Convex validator, inspect the local TypeScript syntax.
// Use the parser that ships with the backend test runner. No HTTP requests,
// storage calls or migration handlers run, including in the negative tests.
const backend = createRequire(new URL("../backend/package.json", import.meta.url));
const { parseSync } = createRequire(backend.resolve("vitest"))("vite");
function declarations(module) {
  const file = new URL(module + ".ts", convex);
  const { program, errors } = parseSync(file.pathname, readFileSync(file, "utf8"));
  if (errors.length) throw new Error(`Cannot inspect ${module}: ${errors[0].message}`);
  const names = new Map();
  for (const statement of program.body) {
    const node = statement.type === "ExportNamedDeclaration" ? statement.declaration : statement;
    if (node?.type === "FunctionDeclaration") names.set(node.id.name, node);
    if (node?.type !== "VariableDeclaration") continue;
    for (const variable of node.declarations) {
      let value = variable.init;
      if (value?.type === "TSSatisfiesExpression") value = value.expression;
      names.set(variable.id.name, value);
    }
  }
  return names;
}

function* nodes(root) {
  if (!root?.type) return;
  yield root;
  for (const child of Object.values(root)) {
    if (Array.isArray(child)) {
      for (const item of child) yield* nodes(item);
    } else if (child?.type) yield* nodes(child);
  }
}

// Changing the index of a released history source changes existing cursors.
const release = declarations("lib/releasedHistory");
const history = release.get("sources").elements.map(source =>
  source.type === "Identifier" ? source.name : `${source.callee.name}:${source.arguments[0]?.value}`);
const indexed = list => list.map((item, index) => `${index}:${item}`);
compare("Released history source", indexed(inventory.history.sources), indexed(history));
const excluded = release.get("excludedPurposes").arguments[0].elements.map(item => item.value);
compare("Released history media exclusion", inventory.history.excludedMediaPurposes, excluded);
for (const [purpose, upload] of Object.entries(inventory.uploads)) {
  if (upload.scope === "support" && !excluded.includes(purpose)) {
    failures.push(`Support purpose ${purpose} must stay out of released history`);
  }
}

// A migration may send only the named fields of the author's own eligible
// records. A new source or a personal/gated field becoming shared needs review.
const importModules = {
  personalSources: "lib/legacyPersonal", planSources: "lib/legacyPlans", dailySources: "lib/legacyDaily",
  gameSources: "lib/legacyGames",
};
const imports = declarations("legacyImport").get("sources").properties.map(entry => entry.argument?.name);
// The stored source name and the next table in Object.keys(sources) determine
// where a partially converted account resumes. Review both levels of ordering.
compare("Legacy import module", indexed(Object.keys(importModules)), indexed(imports));
const importTables = [];
const audiences = { p: "personal", s: "shared", g: "gated" };
const defaultAudience = declarations("lib/legacySource").get("field").params[5]?.right?.value;
for (const [name, module] of Object.entries(importModules)) {
  const names = declarations(module);
  for (const property of names.get(name).properties) {
    const table = property.key.name;
    importTables.push(table);
    const source = property.value.type === "Identifier" ? names.get(property.value.name) : property.value;
    const fields = [];
    const calls = [...nodes(source)].filter(node => node.type === "CallExpression");
    if (calls.some(call => call.callee.name === "piccanteHide")) {
      calls.push(...[...nodes(names.get("piccanteHide"))].filter(node => node.type === "CallExpression"));
    }
    for (const call of calls) {
      if (call.callee.name !== "field") continue;
      const kind = call.arguments[0];
      const scope = call.arguments[5];
      const scopes = scope?.type === "ConditionalExpression" ? [scope.consequent.value, scope.alternate.value] :
        [call.arguments.length === 5 ? defaultAudience : scope?.value];
      // Story Chain's local add(kind, ...) sends each named field through the same validator.
      const kinds = table === "story_chain_stories" && kind.name === "kind"
        ? calls.filter(item => item.callee.name === "add").map(item => item.arguments[0].value)
        : [kind.value];
      for (const audience of scopes) for (const name of kinds) fields.push(`${audiences[audience]}:${name}`);
    }
    const expected = Object.entries(inventory.legacyImport[table] ?? {})
      .flatMap(([scope, kinds]) => kinds.map(kind => `${scope}:${kind}`));
    compare("Legacy import " + table, expected, fields);
    const underlyingTable = table === "board_games_previous" ? "board_games" : table;
    if (!tables.has(underlyingTable)) failures.push(`Legacy import has no table: ${table}`);
  }
}
compare("Legacy import table", indexed(Object.keys(inventory.legacyImport)), indexed(importTables));

// Support evidence follows its own consent and retention policy. Never treat it
// as a private attachment waiting for the owner to re-encrypt it.
const legacyMedia = [];
for (const node of nodes(declarations("lib/legacyMediaSource").get("validKind"))) {
  if (node.type !== "SwitchStatement" || node.discriminant.property?.name !== "upload_purpose") continue;
  for (const branch of node.cases) if (branch.test) legacyMedia.push(branch.test.value);
}
compare("Legacy media purpose", purposes.filter(name => inventory.uploads[name]?.scope !== "support"), legacyMedia);

// Check the source of each HTTP input as well as its name. A proof moving
// from a request header to a query string needs review even with the same key.
function httpInputs(endpoint) {
  const [module, name] = endpoint.split(".");
  const names = declarations(module);
  const pending = new Set([names.get(name)]);
  const inputs = new Set();
  const params = new Set();
  for (const root of pending) {
    for (const node of nodes(root)) {
      if (node.type === "VariableDeclarator" && node.init?.property?.name === "searchParams") {
        params.add(node.id.name);
      }
      if (node.type === "MemberExpression" && node.object.name === "body") {
        inputs.add("body:" + (node.computed ? node.property.value : node.property.name));
      }
      if (node.type !== "CallExpression") continue;
      if (node.arguments.some(arg => arg.name === "request") && names.has(node.callee.name)) {
        pending.add(names.get(node.callee.name));
      }
      const receiver = node.callee.object;
      if (!receiver) continue;
      const key = node.arguments[0]?.value ?? "<dynamic>";
      if (receiver.object?.name === "request" && receiver.property?.name === "headers") {
        inputs.add("header:" + key);
      } else if (params.has(receiver.name) || receiver.property?.name === "searchParams") {
        inputs.add("query:" + key);
      }
    }
  }
  return inputs;
}

let httpCount = 0;
const routes = http.getRoutes().map(([path, method, handler]) => {
  const route = `${method} ${path}`;
  const name = handlers.get(handler);
  const { handler: expected, ...groups } = inventory.http[route] ?? {};
  if (!name || expected !== name) {
    failures.push(`${route} HTTP handler needs review: ${name ?? "unregistered action"}`);
  } else {
    const inputs = httpInputs(name);
    classify(route, groups, inputs, inputClasses);
    httpCount += inputs.size;
  }
  return route;
});
compare("HTTP route", Object.keys(inventory.http), routes);

// Every dedicated encryption suite needs a reproducible entry point. A link
// checks that the guide lists the suite, never that its assertions passed.
const guide = readFileSync(new URL("../docs/backend/encryption-checks.md", import.meta.url), "utf8");
const backendSuites = /^(?:encryption.*|legacy.*|\w*(?:Continuity|Epoch|Encryption)|operationReceipts|widgetProjection|privateInvites)\.test\.ts$/i;
for (const [folder, pattern] of [
  ["ios/PaeoniaAppTests/Encryption", /Tests\.swift$/],
  ["backend/convex", backendSuites],
]) {
  const source = new URL("../" + folder + "/", import.meta.url);
  for (const file of readdirSync(source, { recursive: true })) {
    if (!pattern.test(file.split("/").at(-1))) continue;
    const path = folder + "/" + file;
    if (!guide.includes("](../../" + path + ")")) {
      failures.push(path + " needs a link and scope in the verification guide docs/backend/encryption-checks.md");
    }
  }
}

if (failures.length) {
  console.error("Review the changed paths and update the inventory or the verification guide.");
  console.error(failures.join("\n"));
  process.exitCode = 1;
} else {
  console.log(`Classified ${tables.size} tables, ${fieldCount} fields, ${purposes.length} upload purposes, ` +
    `${rooms.length} relay rooms, ${search.length} search indexes, ${routes.length} HTTP routes (${httpCount} inputs), ` +
    `${operations.length} public operations and ${inputCount} inputs (${freeform.length} v.any()), ` +
    `${history.length} history sources and ${importTables.length} legacy import tables.`);
}
