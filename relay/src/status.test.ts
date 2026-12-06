import assert from "node:assert/strict";
import { test } from "node:test";
import { parseStatus, statusResponse } from "./status.ts";

const maintenance = { en: "Back soon.", nb: "Tilbake snart." };

test("a full status passes through", () => {
  const text = JSON.stringify({ minimum_build: "20261206.1934", maintenance });
  assert.deepEqual(parseStatus(text), { minimum_build: "20261206.1934", maintenance });
});

test("one key alone is kept", () => {
  assert.deepEqual(parseStatus('{"minimum_build":"7"}'), { minimum_build: "7" });
  assert.deepEqual(parseStatus(JSON.stringify({ maintenance })), { maintenance });
});

test("an empty object, a missing secret and bad JSON are open", () => {
  assert.deepEqual(parseStatus("{}"), {});
  assert.deepEqual(parseStatus(undefined), {});
  assert.deepEqual(parseStatus(""), {});
  assert.deepEqual(parseStatus("{not json"), {});
});

test("JSON that is not an object is open", () => {
  for (const text of ["null", "[]", '"20261206.1934"', "5", "true"]) assert.deepEqual(parseStatus(text), {}, text);
});

test("a malformed build is dropped and the valid part stays", () => {
  for (const build of ["", "1.", ".1", "1..2", "1.2-beta", "-1", "v1", " 1", 20261206, null]) {
    assert.deepEqual(parseStatus(JSON.stringify({ minimum_build: build, maintenance })), { maintenance }, String(build));
  }
});

test("a maintenance notice needs both languages with text", () => {
  for (const bad of [{ en: "Back soon." }, { nb: "Tilbake snart." }, { en: "", nb: "x" }, { en: "x", nb: "  " }, { en: 1, nb: "x" }, "down", null, []]) {
    assert.deepEqual(parseStatus(JSON.stringify({ minimum_build: "1.2", maintenance: bad })), { minimum_build: "1.2" }, JSON.stringify(bad));
  }
});

test("other keys are dropped", () => {
  assert.deepEqual(parseStatus(JSON.stringify({ minimum_build: "1", extra: true, maintenance: { ...maintenance, fr: "x" } })), {
    minimum_build: "1",
    maintenance,
  });
});

test("the response is uncached JSON", async () => {
  const response = statusResponse(new Request("https://relay.paeonia.no/status"), JSON.stringify({ maintenance }));
  assert.equal(response.status, 200);
  assert.equal(response.headers.get("Content-Type"), "application/json");
  assert.equal(response.headers.get("Cache-Control"), "no-store");
  assert.deepEqual(await response.json(), { maintenance });
});

test("an open app gets an empty object", async () => {
  assert.deepEqual(await statusResponse(new Request("https://relay.paeonia.no/status"), undefined).json(), {});
});

test("other methods get 405", () => {
  for (const method of ["POST", "PUT", "DELETE", "HEAD"]) {
    assert.equal(statusResponse(new Request("https://relay.paeonia.no/status", { method }), "{}").status, 405, method);
  }
});
