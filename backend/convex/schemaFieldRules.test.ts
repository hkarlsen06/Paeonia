import type { Validator } from "convex/values";
import { describe, expect, test } from "vitest";
import schema from "./schema";

const SNAKE_CASE = /^[a-z][a-z0-9]*(_[a-z0-9]+)*$/;

/** Fields stored as null on purpose, keyed `<table>.<path>`. */
const MAY_STORE_NULL: Record<string, string> = {
  "anniversary_recaps.counting.cursor": "null is the start cursor of a Convex page, and the count passes it back unchanged",
};

type Walked = { path: string; name: string | null; validator: Validator<any, any, any> };

/** Every validator in the schema with its path, from each table's fields down into nested objects, arrays and records. */
function walk(validator: Validator<any, any, any>, path: string, name: string | null, out: Walked[]) {
  out.push({ path, name, validator });
  const v = validator as any;
  switch (v.kind) {
    case "object":
      for (const [field, inner] of Object.entries<Validator<any, any, any>>(v.fields)) walk(inner, `${path}.${field}`, field, out);
      break;
    case "union":
      for (const member of v.members) walk(member, path, null, out);
      break;
    case "array":
      walk(v.element, `${path}[]`, null, out);
      break;
    case "record":
      walk(v.value, `${path}{}`, null, out);
      break;
  }
}

const walked: Walked[] = Object.entries(schema.tables).flatMap(([table, definition]) => {
  const out: Walked[] = [];
  walk((definition as any).validator, table, null, out);
  return out;
});

describe("schema", () => {
  test("covers every table", () => {
    expect(Object.keys(schema.tables).length).toBeGreaterThan(100);
    expect(walked.filter((item) => item.name !== null).length).toBeGreaterThan(1000);
  });

  test("every field name is snake_case", () => {
    const offenders = walked.filter((item) => item.name !== null && !SNAKE_CASE.test(item.name)).map((item) => item.path);
    expect(offenders, "These fields are not snake_case. iOS decodes field names without key conversion, so rename them.").toEqual([]);
  });

  test("no field is stored as null", () => {
    const nullable = walked
      .filter((item) => (item.validator as any).kind === "union")
      .filter((item) => (item.validator as any).members.some((member: any) => member.kind === "null"))
      .map((item) => item.path);
    const offenders = nullable.filter((path) => !(path in MAY_STORE_NULL));
    expect(
      offenders,
      "These fields allow null. Leave an empty optional field out with v.optional(...) and clear it by patching it to undefined, or add the field to MAY_STORE_NULL with the reason null means something.",
    ).toEqual([]);
    const stale = Object.keys(MAY_STORE_NULL).filter((path) => !nullable.includes(path));
    expect(stale).toEqual([]);
  });
});
