// Shared by the tests of a database restore. The two dots in the file name keep Convex from bundling it.
import type { Id } from "./_generated/dataModel";
import { internal } from "./_generated/api";
import { vi } from "vitest";
import schema from "./schema";
import { newTest, type TestConvex } from "./test.setup";

/**
 * A fresh backend with every app table of `t` and the files its backup lists, as `convex import`
 * leaves it: a file keeps its creation time, and no scheduled job or component row comes along, so
 * nothing is queued for the copied rows. A file gets a new storage id here, where an import keeps it.
 */
export async function restored(t: TestConvex, options?: Parameters<typeof newTest>[0]): Promise<TestConvex> {
  const tables = Object.keys(schema.tables) as (keyof typeof schema.tables)[];
  const { rows, files } = await t.run(async (ctx) => ({
    rows: await Promise.all(tables.map(async (table) => ({ table, docs: await ctx.db.query(table).collect() }))),
    files: await ctx.db.system.query("_storage").collect(),
  }));
  const backup = await t.query(internal.backup.list_stored_files, { paginationOpts: { numItems: 10_000, cursor: null } });
  const listed = new Set(backup.page.map((file: { _id: string }) => file._id));
  const fresh = newTest(options);
  const newIds = new Map<string, Id<"_storage">>();
  const now = Date.now();
  for (const file of files) {
    if (!listed.has(file._id)) continue;
    vi.setSystemTime(file._creationTime);
    newIds.set(file._id, await fresh.run((ctx) => ctx.storage.store(new Blob([file._id]))));
  }
  vi.setSystemTime(now);
  await fresh.run(async (ctx) => {
    for (const { table, docs } of rows) {
      for (const { _id, _creationTime, ...fields } of docs) {
        const storageId = "storage_id" in fields ? newIds.get(fields.storage_id as string) : undefined;
        await ctx.db.insert(table, (storageId ? { ...fields, storage_id: storageId } : fields) as never);
      }
    }
  });
  // Both backends share the fake timers, so run out the old one's jobs before the test goes on.
  await t.finishAllScheduledFunctions(vi.runAllTimers);
  vi.setSystemTime(now);
  return fresh;
}
