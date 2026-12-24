import { defineConfig } from "vitest/config";

export default defineConfig({
  test: {
    environment: "edge-runtime",
    reporters: ["dot"],
    silent: "passed-only",
    // Agents run this beside Xcode builds and each other on one 12-core Mac, where a worker per core
    // starved everything, this suite included.
    maxWorkers: process.env.CI ? undefined : 4,
    // The edge-runtime environment copies Node's globals into its VM. Reading
    // Node 26's localStorage without --localstorage-file prints a warning in
    // every worker, and Convex functions have no localStorage anyway.
    execArgv: ["--no-experimental-webstorage"],
    server: { deps: { inline: ["convex-test"] } },
  },
});
