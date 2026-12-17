import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import { enrollPair } from "./encryption.testHelpers";
import { op } from "./media.testing";
import { addDevice, createCouple, newTest } from "./test.setup";

vi.mock("./lib/notifications", async (importOriginal) => ({
  ...(await importOriginal<typeof import("./lib/notifications")>()),
  enqueueLetterNotification: async () => {
    throw new Error("the push queue is down");
  },
}));

beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-11-10T20:00:00.000Z"));
});
afterEach(() => {
  vi.useRealTimers();
});

test("a letter is delivered even when queueing its push throws", async () => {
  const t = newTest();
  const { alice, bob } = await enrollPair(t, await createCouple(t));
  const couple = { first: alice, second: bob };
  await addDevice(t, couple.second.userId);
  const deliverAt = "2026-11-10T21:00:00.000Z";
  const sendAt = async (letterId: string) => {
    const operation = op();
    const revision = operation.p_client_operation_id;
    const intent = [letterId, "send", "at", Date.parse(deliverAt), "-"].join(":");
    return couple.first.as.mutation(api.letters.send_letter, {
      p_letter_id: letterId,
      p_template_key: await alice.seal("letter_template", letterId, revision, "blank".padEnd(16), "g"),
      p_body: await alice.seal("letter_body", letterId, revision, "See you soon", "g"),
      p_delivery_proof: await alice.seal("letter_delivery", intent, revision, "1", "g"),
      p_delivery_kind: "at",
      p_deliver_at: deliverAt,
      ...operation,
    });
  };
  const scheduled = crypto.randomUUID();
  const swept = crypto.randomUUID();
  await sendAt(scheduled);
  await sendAt(swept);

  vi.setSystemTime(new Date("2026-11-10T21:00:00.000Z"));
  await t.mutation(internal.letters.deliver_letter, { letter_id: scheduled });
  await t.mutation(internal.letters.deliver_due_letters, {});
  await vi.runOnlyPendingTimersAsync();
  await t.finishInProgressScheduledFunctions().catch(() => {});

  const waiting = (await couple.second.as.query(api.letters.get_letters, {})).waiting.map((letter) => letter.id);
  expect(waiting.sort()).toEqual([scheduled, swept].sort());
});
