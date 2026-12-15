import { createRequire } from "node:module";
import { createInterface } from "node:readline";

const require = createRequire(new URL("../../backend/package.json", import.meta.url));
const { ConvexClient } = require("convex/browser");
const lines = createInterface({ input: process.stdin });
const line = await new Promise((resolve) => lines.once("line", resolve));
lines.close();
const { host, token, reader } = JSON.parse(line);
if (new URL(host).hostname !== "127.0.0.1") throw Error("local backend only");
const client = new ConvexClient(host, { logger: false });
client.setAuth(async () => token);

let initial;
let sent = false;
const timeout = setTimeout(() => process.exit(2), 60_000);
await new Promise((resolve) => {
  client.onUpdate("stories:get_stories", reader ? { p_reader: reader } : {}, (page) => {
    if (!initial) {
      initial = new Set(page.stories.map(({ id }) => id));
      process.stdout.write("ready\n");
    } else if (!sent && page.stories.some(({ id }) => !initial.has(id))) {
      // This page can exceed the pipe buffer. The other author may
      // update a note while the first frame is still being flushed.
      sent = true;
      process.stdout.write(JSON.stringify(page) + "\n", resolve);
    }
  }, () => process.exit(3));
});
clearTimeout(timeout);
await client.close();
