import { expect, test } from "vitest";
import { api } from "./_generated/api";
import { newTest } from "./test.setup";

test("the sign-in probe reports only whether the caller has an identity", async () => {
  const t = newTest();
  expect(await t.query(api.monitoring.authenticated, {})).toBe(false);
  expect(await t.withIdentity({ subject: "probe" }).query(api.monitoring.authenticated, {})).toBe(true);
  expect(await t.run((ctx) => ctx.db.query("users").first())).toBeNull();
});
