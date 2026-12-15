import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import { b64 } from "./encryption.testHelpers";
import {
  acceptance, approval, challenge, makePeriod, makeVault, paired, replacement, request, signedItem,
} from "./encryptionTrust.testing";
import { sha256Hex } from "./lib/crypto";
import { newUuid } from "./lib/ids";
import { failure } from "./media.testing";
import { relationshipStateOf } from "./test.setup";

type Installed = Awaited<ReturnType<typeof paired>>;
type Vault = Installed["alice"];
type Period = Installed["period"];
type Kind = "rotate" | "abandon" | "released";

beforeEach(() => {
  vi.stubEnv("INVITE_CODE_PEPPER", "synthetic-profile-name-continuity");
  vi.stubEnv("PAEONIA_LEGACY_UNENROLLED", undefined);
});
afterEach(() => vi.unstubAllEnvs());

async function sealed(owner: Vault, period: Period, name: string, revision = newUuid()) {
  return {
    revision,
    personal: await signedItem(owner, period, "profile_name", owner.userId, revision, name, "p"),
    shared: await signedItem(owner, period, "shared_profile_name", owner.userId, `${revision}:${period.epoch.id}`, name, "s"),
  };
}

/** Bob approves a fresh login for already released shared content only. */
async function released({ alice, bob }: Installed, next: Vault) {
  const recovery = await request(alice, next.phone, "released");
  const grant_id = newUuid();
  const device_id = bob.phone.device.id;
  const packet = b64(crypto.getRandomValues(new Uint8Array(128)).buffer);
  const signature = await bob.phone.sign(
    ["history1", challenge(recovery), device_id, grant_id, 0, await sha256Hex(packet)].join("."),
  );
  await bob.as.mutation(api.encryptionHistory.store_page, { id: recovery.id, device_id, grant_id, page: 0, packet, signature });
  await bob.as.mutation(api.encryption.approve_device, await approval(recovery, bob.phone, grant_id));
  return recovery;
}

/** Alice replaces her vault through the public API and the pair agrees on a new epoch. */
async function replaced(installed: Installed, kind: Kind) {
  const { alice, bob, coupleId, period } = installed;
  const next = await makeVault(alice, alice.account);
  const method = kind === "released" ? await released(installed, next) : kind;
  await alice.as.mutation(api.encryption.replace_vault, await replacement(alice, next, method));
  const change = await makePeriod(bob, next, coupleId, period);
  return {
    next, change,
    async reaccept() {
      await bob.as.mutation(api.encryption.propose_epoch, { epoch: change.epoch });
      await next.as.mutation(api.encryption.accept_epoch, await acceptance(change, next.phone));
    },
  };
}

/** Alice has a shared name and a personal nickname for Bob, both sealed to her first archive. */
async function named() {
  const installed = await paired();
  const { alice, coupleId, period } = installed;
  const original = await sealed(alice, period, "Ada");
  await alice.as.mutation(api.identity.update_own_profile, {
    p_display_name: original.personal, p_name_revision: original.revision, p_shared_display_name: original.shared,
  });
  const nicknameRevision = newUuid();
  const nickname = await signedItem(alice, period, "partner_nickname", coupleId, nicknameRevision, "Bobby", "p");
  await alice.as.mutation(api.partnerNickname.set_partner_nickname, {
    p_nickname: nickname, p_nickname_revision: nicknameRevision,
  });
  expect(await relationshipStateOf(installed.bob)).toMatchObject({ partner_account_name: original.shared });
  return { ...installed, original, nickname, nicknameRevision };
}

function seed(owner: Vault, name: { personal: string; revision: string; shared?: string }, replaces?: string) {
  return owner.as.mutation(api.identity.set_profile_name, {
    p_display_name: name.personal, p_name_revision: name.revision, p_shared_display_name: name.shared,
    ...(replaces === undefined ? { p_if_absent: true } : { p_replaces_revision: replaces }),
  });
}

describe("a name sealed to a lost personal key", () => {
  test.each(["abandon", "released"] as const)("after %s and reacceptance, only that revision is replaced", async (kind) => {
    const pair = await named();
    const { alice, bob, original, nickname, nicknameRevision } = pair;
    const { next, change, reaccept } = await replaced(pair, kind);
    await reaccept();

    // The old sealed name still comes back to its owner, and an "if absent" seed does not replace it.
    expect(await alice.as.query(api.identity.get_profile_name_share, {})).toMatchObject({
      display_name: original.personal, name_revision: original.revision, shared: false,
    });
    expect(await relationshipStateOf(bob)).toMatchObject({ partner_account_name: null });
    const provider = await sealed(next, change, "Ada Provider");
    expect((await seed(next, provider))[0]).toMatchObject({ display_name: original.personal });

    // A stale or invented revision, or plaintext, is refused.
    expect((await failure(seed(next, provider, newUuid()))).code).toBe("40001");
    await expect(next.as.mutation(api.identity.set_profile_name, {
      p_display_name: "Ada Provider", p_name_revision: provider.revision, p_replaces_revision: original.revision,
    })).rejects.toThrow();
    expect((await failure(next.as.mutation(api.identity.set_profile_name, {
      p_display_name: provider.personal, p_name_revision: provider.revision, p_if_absent: true,
      p_replaces_revision: original.revision,
    }))).code).toBe("23514");

    expect((await seed(next, provider, original.revision))[0]).toMatchObject({
      display_name: provider.personal, name_revision: provider.revision,
    });
    // A lost response retries the same write. A second seed never replaces the new name.
    expect((await seed(next, provider, original.revision))[0]).toMatchObject({ display_name: provider.personal });
    expect((await failure(seed(next, await sealed(next, change, "Other"), original.revision))).code).toBe("40001");
    expect(await relationshipStateOf(bob)).toMatchObject({
      partner_account_name: provider.shared, partner_name_revision: provider.revision,
    });
    expect(await alice.as.query(api.identity.get_profile_name_share, {})).toMatchObject({ shared: true });

    // A personal nickname is never rewritten or dropped for its owner by a key change.
    expect(await relationshipStateOf(alice)).toMatchObject({
      partner_nickname: nickname, partner_nickname_revision: nicknameRevision,
    });
  });

  test("a name replaced before reacceptance is shared once the pair agrees again", async () => {
    const pair = await named();
    const { alice, bob, original } = pair;
    const { next, change, reaccept } = await replaced(pair, "abandon");
    const provider = await sealed(next, change, "Ada Provider");
    // Before a new epoch is accepted the device seals only the personal copy.
    await seed(next, { personal: provider.personal, revision: provider.revision }, original.revision);
    expect(await alice.as.query(api.identity.get_profile_name_share, {})).toMatchObject({
      display_name: provider.personal, shared: false,
    });
    await reaccept();
    await next.as.mutation(api.identity.share_profile_name, {
      p_name_revision: provider.revision, p_shared_display_name: provider.shared,
    });
    expect(await relationshipStateOf(bob)).toMatchObject({ partner_account_name: provider.shared });
  });

  test("an ordinary rotation keeps the name, so it is never replaced", async () => {
    const pair = await named();
    const { alice, original } = pair;
    const { next, change, reaccept } = await replaced(pair, "rotate");
    await reaccept();
    const provider = await sealed(next, change, "Ada Provider");
    expect(await failure(seed(next, provider, original.revision))).toMatchObject({
      code: "23514", message: "profile name is still readable",
    });
    expect((await seed(next, provider))[0]).toMatchObject({ display_name: original.personal });
    expect(await alice.as.query(api.identity.get_profile_name_share, {})).toMatchObject({
      display_name: original.personal, name_revision: original.revision,
    });
  });

  test("a name chosen after starting over is never replaced as lost", async () => {
    const pair = await named();
    const { original } = pair;
    const { next, change, reaccept } = await replaced(pair, "abandon");
    await reaccept();
    const chosen = await sealed(next, change, "Ada Chosen");
    await next.as.mutation(api.identity.update_own_profile, {
      p_display_name: chosen.personal, p_name_revision: chosen.revision, p_shared_display_name: chosen.shared,
    });
    const provider = await sealed(next, change, "Ada Provider");
    expect((await failure(seed(next, provider, original.revision))).code).toBe("40001");
    expect((await failure(seed(next, provider, chosen.revision))).code).toBe("23514");
    expect(await next.as.query(api.identity.get_profile_name_share, {})).toMatchObject({
      display_name: chosen.personal, shared: true,
    });
  });
});
