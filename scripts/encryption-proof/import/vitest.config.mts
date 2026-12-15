import base from "../../../backend/vitest.config.ts";
import { fileURLToPath } from "node:url";

export default {
  ...base,
  root: fileURLToPath(new URL("../../..", import.meta.url)),
  test: {
    ...base.test,
    include: ["scripts/encryption-proof/import/Convex.proof.ts"],
    globals: true,
    silent: false,
    testTimeout: 60_000,
  },
};
