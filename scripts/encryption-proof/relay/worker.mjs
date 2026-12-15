// Wrangler's own workerd, with disposable storage, a loopback listener and no upstream.
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { randomBytes } from "node:crypto";
import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { resolve } from "node:path";

const root = resolve(".build/e2ee/relay-integration");
const require = createRequire(resolve(process.argv[2], "wrangler/package.json"));
const { Miniflare, convertV4MiniflareOptions } = require("miniflare");
const { buildSync } = require("esbuild");
const config = readFileSync("relay/wrangler.toml", "utf8");
const compatibilityDate = /^compatibility_date = "([^"]+)"/m.exec(config)?.[1];
assert(compatibilityDate && config.includes('class_name = "CanvasRoom"'));
const script = buildSync({
  entryPoints: ["scripts/encryption-proof/relay/local-worker.ts"], bundle: true, format: "esm", platform: "browser",
  target: "esnext", external: ["cloudflare:*"], write: false,
}).outputFiles[0].text;
const secret = randomBytes(32).toString("hex");
process.chdir(root);
const runtime = new Miniflare(convertV4MiniflareOptions({
  host: "127.0.0.1", port: 0, cf: false, modules: true, script, compatibilityDate,
  bindings: { RELAY_TICKET_SECRET: secret },
  durableObjects: { ROOMS: { className: "CanvasRoom", useSQLite: true } },
  outboundService: () => new Response("No upstream in the local proof", { status: 403 }),
}));
let child;
const stop = () => child?.kill();
process.once("SIGINT", stop);
process.once("SIGTERM", stop);
try {
  const url = await runtime.ready;
  assert.equal(url.hostname, "127.0.0.1");
  assert.equal(url.protocol, "http:");
  const port = url.port;
  assert(port);
  console.log("Local workerd started with the production relay and a disposable CanvasRoom");
  child = spawn(process.execPath, [
    "node_modules/vitest/vitest.mjs", "run", "deviceJourney.test.ts", "--maxWorkers=1", "--testTimeout=60000", "--no-cache",
  ], {
    cwd: root, stdio: "inherit",
    env: { ...process.env, PAEONIA_LIVE_RELAY_URL: "ws://127.0.0.1:" + port + "/canvas",
      PAEONIA_LIVE_RELAY_SECRET: secret, INVITE_CODE_PEPPER: randomBytes(32).toString("hex") },
  });
  process.exitCode = await new Promise((done, reject) => {
    child.once("error", reject);
    child.once("exit", (code) => done(code ?? 1));
  });
} finally {
  await runtime.dispose();
}
