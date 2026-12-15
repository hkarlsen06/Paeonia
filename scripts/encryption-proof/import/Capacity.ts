import type { FunctionArgs, FunctionReference } from "convex/server";
import { api } from "../../../backend/convex/_generated/api";
import { getByUuid } from "../../../backend/convex/lib/db";
import { sealedHeader, verifySignature } from "../../../backend/convex/lib/encryption";
import { failure } from "../../../backend/convex/media.testing";
import type { TestConvex, TestUser } from "../../../backend/convex/test.setup";

type Restoration = FunctionArgs<typeof api.encryption.restore_archives>;

async function refused(call: Promise<unknown>) {
  const errorData = await failure(call);
  expect(errorData.code).toBe("42501");
  return { status: "error", errorData };
}

export function capacityProof(t: TestConvex, owner: TestUser) {
  const directory = () => owner.as.query(api.encryption.directory_state, {});
  const prior = new Map<string, string>();
  const notes = new Set<string>();
  const nicknames = new Set<string>();
  let reads = 0;
  let signedOut = false;
  let missingWitness = false;
  let current: string | undefined;

  return {
    // Only consumed requests age out. New challenges must agree with the Swift clock.
    async expireConsumed(id: string) {
      await t.run(async ctx => {
        const request = await getByUuid(ctx, "encryption_requests", id);
        if (!request?.consumed_at || request.user_id !== owner.userId) throw new Error("missing enrollment");
        await ctx.db.patch(request._id, { expires_at: request.consumed_at });
      });
    },

    signOut() {
      expect(missingWitness && !signedOut).toBe(true);
      signedOut = true;
    },

    async restore(args: Record<string, unknown>) {
      const command = args as Restoration;
      const before = await directory();
      expect(before.account.devices).toHaveLength(32);
      expect(before.account.devices.every(d => !d.revoked_at)).toBe(true);
      expect(before.requests).toHaveLength(0);
      expect(command.records).toHaveLength(1);
      const { evidence, device, previous_device: witness } = command.records[0];
      expect(evidence.kind).toBe("rotate");
      if (!witness) {
        expect(!signedOut && !missingWitness).toBe(true);
        const result = await refused(owner.as.mutation(api.encryption.restore_archives, command));
        expect(await directory()).toEqual(before);
        missingWitness = true;
        return result;
      }
      expect(signedOut).toBe(true);
      expect(evidence.previous_device_id).toBe(witness.id);
      for (const old of before.account.devices) prior.set(old.id, old.signing_key);
      expect(prior.has(witness.id)).toBe(false);
      const value = await owner.as.mutation(api.encryption.restore_archives, command);
      const { account, epochs } = await directory();
      expect(account.installation).toEqual(evidence);
      expect(account.import_revision).toBe(before.account.import_revision);
      expect(account.devices.filter(d => !d.revoked_at)).toMatchObject([device]);
      const retired = account.devices.filter(d => d.revoked_at);
      expect(retired).toHaveLength(33);
      for (const old of [...before.account.devices, witness]) {
        expect(retired.find(d => d.id === old.id)).toMatchObject(old);
      }
      expect(epochs).toMatchObject([{ ended_at: expect.any(String) }]);
      await refused(owner.as.mutation(api.encryption.restore_archives, command));
      current = device.id;
      return { status: "success", value };
    },

    async retiredWrite(path: string, args: Record<string, unknown>, mutation: FunctionReference<"mutation">) {
      const note = path === "stories:set_note";
      const wire = String(note ? args.p_text : args.p_nickname);
      const header = sealedHeader(wire);
      if (note && header.device === current) return;
      const key = prior.get(header.device);
      if (!key) throw new Error("unexpected writer");
      expect(header.author).toBe(owner.userId);
      expect(header.audience).toBe(note ? "s" : "p");
      await verifySignature(key, wire.slice(0, wire.lastIndexOf(".")), header.signature);
      (note ? notes : nicknames).add(header.device);
      return refused(owner.as.mutation(mutation, args));
    },

    async refuseRead(call: Promise<unknown>) {
      ++reads;
      return refused(call);
    },

    verify() {
      expect(current).toBeDefined();
      expect(prior.size).toBe(32);
      expect(notes).toEqual(new Set(prior.keys()));
      expect(nicknames).toEqual(notes);
      expect(reads).toBe(32);
      console.info("Verified explicit renewal, a retired witness and both history readers. " +
        "All 32 retired phones were denied shared writes, personal writes and protected reads.");
    },
  };
}
