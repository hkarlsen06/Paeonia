import { Workpool } from "@convex-dev/workpool";
import { components } from "../_generated/api";

/**
 * Every step of a "Download my data" build (`dataExportBuild.ts`). A step that builds a zip holds up
 * to `PART_LIMIT_BYTES` of files in memory, so one runs at a time across all downloads, and many
 * people asking at once wait in line instead of running the server out of memory. A step handles
 * its own failure (`giveUp`), so the pool does not retry it.
 */
export const dataExportWorkpool = new Workpool(components.dataExportWorkpool, {
  maxParallelism: 1,
  retryActionsByDefault: false,
});
