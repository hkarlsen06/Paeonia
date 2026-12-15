import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import { activate, makePeriod, makeVault, paired, replacement, signedItem } from "./encryptionTrust.testing";
import { newUuid } from "./lib/ids";
import { failure, op } from "./media.testing";

beforeEach(() => {
  vi.useFakeTimers();
  vi.stubEnv("INVITE_CODE_PEPPER", "synthetic-reader-approval");
  vi.stubEnv("PAEONIA_LEGACY_UNENROLLED", undefined);
});

afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllEnvs();
});

type Vault = Awaited<ReturnType<typeof makeVault>>;
type Period = Awaited<ReturnType<typeof makePeriod>>;

async function authorization(owner: Vault, current: Period, route = "letters:get_letters") {
  const header = [
    "read1", owner.userId, owner.account.archive_id, owner.phone.device.id,
    current.epoch.couple_id, current.epoch.id, route,
  ].join(".");
  return { p_reader: header + "." + await owner.phone.sign(header) };
}

const refused = async (call: Promise<unknown>) => {
  expect(await failure(call)).toMatchObject({ code: "42501" });
};

describe("access to content withheld across a device removal", () => {
  test("removed installations cannot read or advance a creative or board game", async () => {
    const { alice, bob, period, coupleId } = await paired();
    const next = await makeVault(alice, alice.account);
    await alice.as.mutation(api.encryption.replace_vault, await replacement(alice, next, "rotate"));
    const active = await makePeriod(bob, next, coupleId, period);
    await activate(bob, next, active);
    await refused(alice.as.query(api.storyChain.get_story_chain, {}));
    await refused(alice.as.query(api.boardGames.get_board_games, {}));
    await refused(alice.as.query(api.drawAndGuess.get_draw_and_guess, {}));
    await refused(alice.as.mutation(api.storyChain.ensure_story_chain_game, {}));
    const current = await authorization(next, active, "storyChain:get_story_chain");
    await refused(alice.as.query(api.storyChain.get_story_chain, await authorization(alice, period, "storyChain:get_story_chain")));
    await refused(alice.as.query(api.drawAndGuess.get_draw_and_guess, current));
    await refused(alice.as.query(api.boardGames.get_board_games, current));
    expect(await next.as.query(api.storyChain.get_story_chain, current)).toMatchObject({ game: null });
    await next.as.query(api.boardGames.get_board_games, await authorization(next, active, "boardGames:get_board_games"));
    await next.as.query(api.drawAndGuess.get_draw_and_guess, await authorization(next, active, "drawAndGuess:get_draw_and_guess"));
  });

  test("a timed letter sealed before removal can be opened only through the replacement phone", async () => {
    const { t, alice, bob, period, coupleId } = await paired();
    const operation = op();
    const revision = operation.p_client_operation_id;
    const id = newUuid();
    const when = Date.now() + 86_400_000;
    const body = await signedItem(alice, period, "letter_body", id, revision, "see you tomorrow", "g");
    const template = await signedItem(alice, period, "letter_template", id, revision, "miss_you".padEnd(16), "g");
    const proof = await signedItem(alice, period, "letter_delivery", [id, "send", "at", when, "-"].join(":"), revision, "1", "g");
    await alice.as.mutation(api.letters.send_letter, {
      ...operation, p_letter_id: id, p_delivery_kind: "at", p_deliver_at: new Date(when).toISOString(),
      p_body: body, p_template_key: template, p_delivery_proof: proof,
    });
    const open = (reader = {}) => bob.as.mutation(api.letters.open_letter, { p_letter_id: id, ...reader });
    await refused(open());
    const retired = await authorization(bob, period, "letters:open_letter");
    const next = await makeVault(bob, bob.account);
    await bob.as.mutation(api.encryption.replace_vault, await replacement(bob, next, "rotate"));
    const current = await makePeriod(next, alice, coupleId, period);
    await activate(next, alice, current);
    const trusted = await authorization(next, current, "letters:open_letter");
    await refused(open(trusted));
    vi.setSystemTime(when);
    await t.mutation(internal.letters.deliver_letter, { letter_id: id });
    await refused(open());
    await refused(open(retired));
    await refused(open(await authorization(next, current)));
    expect(await open(trusted)).toMatchObject({ body, template_key: template });
    await refused(open(retired));
    const inbox = await bob.as.query(api.letters.get_letters, await authorization(next, current));
    expect(JSON.stringify(inbox)).toContain(body);
  });

  test("the same login cannot fetch gated content after replacement without this period's installation", async () => {
    const { alice, bob, period, coupleId } = await paired();
    const next = await makeVault(alice, alice.account);
    await alice.as.mutation(api.encryption.replace_vault, await replacement(alice, next, "rotate"));

    // Access to the public devices directory stays available for re-verification.
    expect((await alice.as.query(api.encryption.directory_state, {})).account.user_id).toBe(alice.userId);
    await refused(alice.as.query(api.letters.get_letters, {}));
    const active = await makePeriod(next, bob, coupleId, period);
    const current = await authorization(next, active);
    await refused(alice.as.query(api.letters.get_letters, current));
    await activate(next, bob, active);

    await refused(alice.as.query(api.letters.get_letters, {}));
    await refused(alice.as.query(api.letters.get_letters, await authorization(alice, period)));
    await refused(alice.as.query(api.letters.get_letters, await authorization(alice, active)));
    await refused(alice.as.query(api.letters.get_letters, await authorization(next, period)));
    await refused(alice.as.query(api.letters.get_letters, await authorization(bob, active)));
    await refused(alice.as.query(api.letters.get_letters, await authorization(next, active, "media:get_media_signed_url")));
    const renamed = current.p_reader.replace(":get_letters", ":get_legacy");
    await refused(alice.as.query(api.letters.get_letters, { ...current, p_reader: renamed }));
    const misattributed = await authorization({ ...next, phone: { ...next.phone, sign: alice.phone.sign } }, active);
    await refused(alice.as.query(api.letters.get_letters, misattributed));
    expect(await alice.as.query(api.letters.get_letters, current)).toHaveProperty("sent");

    const later = await makeVault(next, next.account);
    await alice.as.mutation(api.encryption.replace_vault, await replacement(next, later, "rotate"));
    await refused(alice.as.query(api.letters.get_letters, current));
  });
});
