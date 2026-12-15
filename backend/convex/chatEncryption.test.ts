import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import { answeredRound, answerIdOf, seedQuestion } from "./dailyChat.setup";
import { encryptedPair } from "./encryption.testHelpers";
import { sha256Hex } from "./lib/crypto";
import { getByUuid } from "./lib/db";
import { newUuid } from "./lib/ids";
import { nowIso } from "./lib/time";
import { op } from "./media.testing";
import { makeAsset, makeMemory } from "./reports.fixtures";
import { addDevice } from "./test.setup";

type Pair = Awaited<ReturnType<typeof encryptedPair>>;
type Member = Pair["alice"];

beforeEach(() => { vi.useFakeTimers(); });
afterEach(() => { vi.useRealTimers(); });

async function sendProof(
  user: Member, route: string, revision: string, body: string, reply = "", media: string[] = [], once = false, message = revision,
) {
  const links = await sha256Hex([reply, media.join(","), once ? "1" : "0"].join("|"));
  const digest = await sha256Hex([route, message, links, body ? await sha256Hex(body) : "-"].join("|"));
  return user.seal("thread_send", digest, revision, "1");
}

async function create({ alice, coupleId }: Pair, text: string) {
  const operation = op();
  const id = operation.p_client_operation_id;
  const body = await alice.seal("thread_body", id, id, text);
  const proof = await sendProof(alice, `couple:${coupleId}`, id, body);
  const args = { ...operation, p_couple_id: coupleId, p_body: body, p_message_auth: proof };
  const send = () => alice.as.mutation(api.threads.create_couple_thread_with_message, args);
  const [message] = await send();
  return { ...message, send, id, body };
}

async function edit(user: Member, id: string, previous: string, text: string) {
  const revision = newUuid();
  const body = await user.seal("thread_body", id, revision, text);
  const object = `${id}:${previous}:${await sha256Hex(body)}`;
  return {
    p_message_id: id, p_body: body, p_body_revision: revision, p_expected_revision: previous,
    p_message_auth: await user.seal("thread_edit", object, revision, "1"),
  };
}

async function revoke({ alice, t }: Pair) {
  await t.run(async ctx => {
    const device = await getByUuid(ctx, "encryption_devices", alice.deviceId);
    await ctx.db.patch(device!._id, { revoked_at: nowIso() });
  });
}

describe("encrypted chat", () => {
  test("saves no searchable text, authenticates before deduplication, and exposes stable row bindings on reads", async () => {
    const pair = await encryptedPair();
    const { bob, t } = pair;
    const marker = "secret-chat-" + newUuid();
    const { thread_id, message_id, send, body, id } = await create(pair, marker);
    expect(message_id).toBe(id);
    expect(await send()).toEqual([{ thread_id, message_id }]);
    const stored = await t.run(async ctx => Promise.all([
      ctx.db.query("thread_messages").collect(), ctx.db.query("notification_outbox").collect(),
      ctx.db.query("client_operations").collect(), ctx.db.query("couple_activity_events").collect(),
    ]));
    expect(stored[0]).toHaveLength(1);
    expect(stored[0][0]).toMatchObject({ id, sealed_body: body, body_revision: id });
    expect(stored[0][0].body).toBeUndefined();
    const auth = stored[0][0].message_auth;
    expect(auth).toMatchObject({
      proof: expect.any(String), original: await sha256Hex(body), links: await sha256Hex("||0"), route: `couple:${pair.coupleId}`,
    });
    expect(JSON.stringify(stored.slice(1))).not.toContain(body);
    const page = await bob.as.query(api.threads.get_thread_messages, { p_thread_id: thread_id, p_limit: 50 });
    const summaries = await bob.as.query(api.threads.get_conversation_threads, {});
    expect(page.messages).toMatchObject([{ message_id: id, body, body_revision: id, message_auth: auth }]);
    expect(summaries).toMatchObject([{ last_message_id: id, last_message_body: body, last_message_body_revision: id, last_message_auth: auth }]);
    expect(JSON.stringify([stored, page, summaries])).not.toContain(marker);
    await revoke(pair);
    await expect(send()).rejects.toThrow();
  });

  test("rejects plaintext, malformed, oversize, wrong author, scope, item, revision, audience and routing", async () => {
    const { alice, bob, coupleId, t } = await encryptedPair();
    const operation = op();
    const id = operation.p_client_operation_id;
    const args = { ...operation, p_couple_id: coupleId };
    const write = (p_body: string, p_message_auth?: string) =>
      alice.as.mutation(api.threads.create_couple_thread_with_message, { ...args, p_body, p_message_auth });
    for (const body of [
      "plain", "p1.invalid", await alice.seal("thread_body", id, id, "x".repeat(16_001)),
      await bob.seal("thread_body", id, id, "wrong author"), await alice.seal("note", id, id, "wrong kind"),
      await alice.seal("thread_body", newUuid(), id, "wrong item"), await alice.seal("thread_body", id, newUuid(), "wrong revision"),
      await alice.seal("thread_body", id, id, "private", "p"), await alice.seal("thread_body", id, id, ""),
    ]) {
      await expect(write(body, await sendProof(alice, `couple:${coupleId}`, id, body))).rejects.toThrow();
    }
    const body = await alice.seal("thread_body", id, id, "valid");
    await expect(write(body)).rejects.toThrow();
    await expect(write(body, await sendProof(alice, `call:${coupleId}`, id, body))).rejects.toThrow();
    expect(await t.run(ctx => ctx.db.query("thread_messages").collect())).toEqual([]);
    expect(await t.run(ctx => ctx.db.query("client_operations").collect())).toEqual([]);
  });

  test("keeps reply references, rejects stale edits and clears protected text and reactions on takeback", async () => {
    const pair = await encryptedPair();
    const { alice, bob, t } = pair;
    const { thread_id, id } = await create(pair, "first");
    const operation = op();
    const replyId = operation.p_client_operation_id;
    const body = await bob.seal("thread_body", replyId, replyId, "reply");
    const proof = await sendProof(bob, `thread:${thread_id}`, replyId, body, `message:${id}`);
    const args = { ...operation, p_thread_id: thread_id, p_body: body, p_message_auth: proof };
    await expect(bob.as.mutation(api.threads.send_thread_message, args)).rejects.toThrow();
    await bob.as.mutation(api.threads.send_thread_message, { ...args, p_reply_to_message_id: id });
    const auth = await t.run(async ctx => (await getByUuid(ctx, "thread_messages", id))?.message_auth);
    const edit1 = await edit(alice, id, id, "second");
    const stale = await edit(alice, id, id, "still second");
    await expect(bob.as.mutation(api.threads.edit_thread_message, edit1)).rejects.toThrow();
    await expect(alice.as.mutation(api.threads.edit_thread_message, { p_message_id: id, p_body: "clear" })).rejects.toThrow();
    await alice.as.mutation(api.threads.edit_thread_message, edit1);
    await alice.as.mutation(api.threads.edit_thread_message, edit1);
    await expect(alice.as.mutation(api.threads.edit_thread_message, stale)).rejects.toThrow();
    await expect(alice.as.mutation(api.threads.edit_thread_message, { ...stale, p_expected_revision: edit1.p_body_revision })).rejects.toThrow();
    const edit2 = await edit(alice, id, edit1.p_body_revision, "third");
    await alice.as.mutation(api.threads.edit_thread_message, edit2);
    await expect(alice.as.mutation(api.threads.edit_thread_message, edit1)).rejects.toThrow();
    const read = () => bob.as.query(api.threads.get_thread_messages, { p_thread_id: thread_id, p_limit: 50 });
    const page = await read();
    expect(page.messages).toEqual(expect.arrayContaining([
      expect.objectContaining({ message_id: id, body: edit2.p_body, body_revision: edit2.p_body_revision, message_auth: auth }),
      expect.objectContaining({ message_id: replyId, reply_to_message_id: id, body, message_auth: expect.objectContaining({ proof }) }),
    ]));
    const reaction = op();
    const emoji = await bob.seal("reaction", `thread_message:${id}`, reaction.p_client_operation_id, "🙌");
    await bob.as.mutation(api.reactions.set_reaction, { p_operation: reaction, p_kind: "thread_message", p_target_id: id, p_emoji: emoji });
    await alice.as.mutation(api.threads.delete_thread_message, { ...op(), p_message_id: id });
    const row = await t.run(ctx => getByUuid(ctx, "thread_messages", id));
    expect(row?.deleted_at).toBeDefined();
    expect(row?.message_auth).toBeUndefined();
    expect([row?.body, row?.sealed_body, row?.body_revision]).toEqual([undefined, undefined, undefined]);
    expect(await t.run(ctx => ctx.db.query("reactions").collect())).toEqual([]);
    expect((await read()).messages).toEqual(expect.arrayContaining([
      expect.objectContaining({ message_id: id, body: null, reactions: [] }),
      expect.objectContaining({ message_id: replyId, reply_to_message_id: id }),
    ]));
  });

  test("a sender-chosen message id cannot displace the eventual call row", async () => {
    const { alice, bob, coupleId, t } = await encryptedPair();
    const id = newUuid();
    await bob.as.mutation(api.calls.start_call, { p_call_id: id, p_device_id: bob.deviceId, p_video: false });
    const body = await alice.seal("thread_body", id, id, "collision");
    const proof = await sendProof(alice, `couple:${coupleId}`, id, body);
    await expect(alice.as.mutation(api.threads.create_couple_thread_with_message, {
      ...op(id), p_couple_id: coupleId, p_body: body, p_message_auth: proof,
    })).rejects.toThrow();
    await alice.as.mutation(api.calls.decline_call, { p_call_id: id });
    const row = await t.run(ctx => getByUuid(ctx, "thread_messages", id));
    expect(row?.call?.outcome).toBe("missed");
    expect(row?.sealed_body).toBeUndefined();
  });

  test("decline replies authenticate the exact call, even on retries", async () => {
    const pair = await encryptedPair();
    const { alice, bob, t } = pair;
    const id = newUuid();
    const callId = newUuid();
    await bob.as.mutation(api.calls.start_call, { p_call_id: callId, p_device_id: bob.deviceId, p_video: false });
    const body = await alice.seal("thread_body", id, id, "decline-marker");
    const args = { ...op(id), p_call_id: callId, p_reply: body };
    const send = (proof: string) => alice.as.mutation(api.calls.decline_call, { ...args, p_message_auth: proof });
    await expect(alice.as.mutation(api.calls.decline_call, { ...args, p_reply: "clear" })).rejects.toThrow();
    await expect(send(await sendProof(alice, `call:${newUuid()}`, id, body))).rejects.toThrow();
    expect(await t.run(ctx => ctx.db.query("calls").collect())).toHaveLength(1);
    const proof = await sendProof(alice, `call:${callId}`, id, body);
    const posted = await send(proof);
    expect(posted?.reply_message_id).toBe(id);
    expect(await send(proof)).toEqual(posted);
    const row = await t.run(ctx => getByUuid(ctx, "thread_messages", id));
    expect(row).toMatchObject({ sealed_body: body, body_revision: id, reply_to_message_id: callId });
    expect(row?.body).toBeUndefined();
    await revoke(pair);
    await expect(send(proof)).rejects.toThrow();
  });
});

describe("protected thread subjects and reactions", () => {
  test("first messages for memory, story, game and daily retain encrypted bodies and authorized references", async () => {
    const { t, alice, bob, coupleId, pairId } = await encryptedPair();
    const couple = { first: alice, second: bob, coupleId, pairId };
    const memory = await makeMemory(t, couple);
    const storyId = newUuid();
    await t.run(ctx => ctx.db.insert("stories", {
      id: storyId, couple_id: coupleId, author_user_id: bob.userId, media_asset_id: newUuid(),
      created_at: nowIso(), updated_at: nowIso(),
    }));
    const question = await seedQuestion(t);
    const instanceId = await answeredRound(t, couple, question);
    const answerId = await answerIdOf(t, instanceId, bob);
    const first = async (route: string, reply?: string) => {
      const operation = op();
      const id = operation.p_client_operation_id;
      const body = await alice.seal("thread_body", id, id, "subject-" + id);
      return { ...operation, p_body: body, p_message_auth: await sendProof(alice, route, id, body, reply) };
    };
    const daily = await first(`daily:${question.id}`, `answer:${answerId}`);
    const [dailyMessage] = await alice.as.mutation(api.threads.create_daily_question_thread_with_message, {
      ...daily, p_couple_id: coupleId, p_question_id: question.id, p_reply_to_answer_id: answerId,
    });
    const memoryArgs = { ...await first(`memory:${memory.id}`), p_memory_id: memory.id };
    const storyArgs = { ...await first(`story:${storyId}`), p_story_id: storyId };
    const [memoryMessage] = await alice.as.mutation(api.threads.create_memory_thread_with_message, memoryArgs);
    const [storyMessage] = await alice.as.mutation(api.threads.create_story_thread_with_message, storyArgs);
    const gameArgs = { ...await first("game:connect_four"), p_couple_id: coupleId, p_game_kind: "connect_four" as const };
    await alice.as.mutation(api.threads.create_game_thread_with_message, gameArgs);
    const timeline = await bob.as.query(api.gameConversations.get_game_chat_timeline, {
      p_couple_id: coupleId, p_game_kind: "connect_four",
    });
    expect(timeline.messages).toMatchObject([{ body: gameArgs.p_body, body_revision: gameArgs.p_client_operation_id }]);
    for (const { thread_id, message_id } of [memoryMessage, storyMessage, dailyMessage]) {
      const page = await bob.as.query(api.threads.get_thread_messages, { p_thread_id: thread_id, p_limit: 50 });
      expect(page.messages).toMatchObject([{ message_id, body_revision: message_id, body: expect.stringMatching(/^p1\./) }]);
      if (message_id === dailyMessage.message_id) expect(page.messages[0].reply_to_answer_id).toBe(answerId);
    }
    const operation = op();
    const emoji = await alice.seal("reaction", `daily_answer:${answerId}`, operation.p_client_operation_id, "👩‍👩‍👦");
    await alice.as.mutation(api.reactions.set_reaction, { p_operation: operation, p_kind: "daily_answer", p_target_id: answerId, p_emoji: emoji });
    const chat = await bob.as.query(api.dailyQuestionChat.get_daily_question_chat, { p_couple_id: coupleId, p_question_id: question.id });
    expect(chat.reactions).toMatchObject([{ answer_id: answerId, emoji, emoji_revision: operation.p_client_operation_id }]);
    expect((await bob.as.query(api.reactions.get_reactions, {})).reactions).toEqual([]);
  });

  test("a private emoji never reaches an alert. Replay, substitution and unauthenticated removal cannot reset the reaction", async () => {
    const pair = await encryptedPair();
    const { t, alice, bob, coupleId, pairId } = pair;
    const { id } = await makeMemory(t, { first: bob, second: alice, coupleId, pairId });
    await addDevice(t, bob.userId, { locale: "en", token: "synth" });
    const target = { p_kind: "memory" as const, p_target_id: id };
    const operation = op();
    const revision = operation.p_client_operation_id;
    const emoji = await alice.seal("reaction", `memory:${id}`, revision, "🙌");
    const send = () => alice.as.mutation(api.reactions.set_reaction, { ...target, p_operation: operation, p_emoji: emoji });
    for (const value of ["🙌", null, "p1.bad", await alice.seal("reaction", `story:${id}`, revision, "🙌"),
        await alice.seal("reaction", `memory:${id}`, revision, "X".repeat(129)), await bob.seal("reaction", `memory:${id}`, revision, "🙌")]) {
      await expect(alice.as.mutation(api.reactions.set_reaction, { ...target, p_operation: operation, p_emoji: value })).rejects.toThrow();
    }
    await send();
    await send();
    const feed = () => bob.as.query(api.reactions.get_reactions, {});
    expect((await feed()).reactions).toMatchObject([{ target_id: id, user_id: alice.userId, emoji, emoji_revision: revision }]);
    const alerts = await t.run(ctx => ctx.db.query("notification_outbox").collect());
    expect(alerts).toHaveLength(1);
    expect(JSON.stringify(alerts)).not.toContain("🙌");
    expect(JSON.stringify(alerts)).not.toContain(emoji);
    expect(JSON.stringify(alerts)).not.toContain("emoji");
    await expect(alice.as.mutation(api.reactions.set_reaction, { ...target, p_emoji: null })).rejects.toThrow();
    const removal = op();
    const removed = await alice.seal("reaction", `memory:${id}`, removal.p_client_operation_id, "");
    await alice.as.mutation(api.reactions.set_reaction, { ...target, p_operation: removal, p_emoji: removed });
    await send();
    expect((await feed()).reactions).toMatchObject([{ target_id: id, emoji: null }]);
    await revoke(pair);
    await expect(send()).rejects.toThrow();
  });
});

async function attachment(pair: Pair, options: { encrypted?: boolean; voice?: boolean } = {}) {
  const { t, alice, bob, coupleId, pairId } = pair;
  const parent = newUuid();
  const reservation = newUuid();
  const asset = await makeAsset(t, { first: alice, second: bob, coupleId, pairId }, { bytes: "x".repeat(120) });
  const type = options.voice ? "voice" : "image";
  const purpose = options.voice ? "voice_note" : "thread_media";
  const description = await alice.seal("media_description", asset.id, reservation, "private description", "g");
  const descriptor = await alice.seal(
    `media_${purpose}`, `${asset.id}:${parent}:${type}`, `${reservation}:${asset.size}:${asset.sha}`, "descriptor", "g",
  );
  await t.run(async ctx => {
    const row = await getByUuid(ctx, "media_assets", asset.id);
    await ctx.db.patch(row!._id, {
      reserved_parent_kind: "thread_message_media", reserved_parent_id: parent, reserved_by_client_operation_id: reservation,
      media_type: type, expected_media_type: type, upload_purpose: purpose,
      ...(options.encrypted !== false ? {
        mime_type: "application/octet-stream", storage_path: `${coupleId}/${asset.id}.bin`,
        encrypted_descriptor: descriptor, accessibility_text: description,
      } : {}),
    });
  });
  return { id: asset.id, parent, descriptor, description, reservation };
}

describe("encrypted attachment references", () => {
  test("rejects legacy joins and authorizes the caption against the reserved parent id", async () => {
    const pair = await encryptedPair();
    const { alice, bob, coupleId, t } = pair;
    const asset = await attachment(pair);
    const legacy = await attachment(pair, { encrypted: false });
    const operation = op();
    const revision = operation.p_client_operation_id;
    const send = async (assetId: string, object: string) => {
      const body = await alice.seal("thread_body", object, revision, "caption-canary");
      const proof = await sendProof(alice, `couple:${coupleId}`, revision, body, "", [assetId], false, object);
      return alice.as.mutation(api.threads.create_couple_thread_with_message, {
        ...operation, p_couple_id: coupleId, p_body: body, p_media_asset_ids: [assetId], p_message_auth: proof,
      });
    };
    await expect(send(legacy.id, legacy.parent)).rejects.toThrow();
    await expect(send(asset.id, revision)).rejects.toThrow();
    expect(await t.run(ctx => ctx.db.query("thread_message_media").collect())).toEqual([]);
    const [{ thread_id, message_id }] = await send(asset.id, asset.parent);
    expect(message_id).toBe(asset.parent);
    const page = await bob.as.query(api.threads.get_thread_messages, { p_thread_id: thread_id, p_limit: 10 });
    expect(page.messages).toMatchObject([{
      message_id: asset.parent, body_revision: revision,
      media: [{
        media_asset_id: asset.id, accessibility_text: asset.description, mime_type: "application/octet-stream",
        encrypted_media: {
          id: asset.id, encrypted_descriptor: asset.descriptor, reserved_parent_id: asset.parent,
          reserved_by_client_operation_id: asset.reservation, owner_user_id: alice.userId,
        },
      }],
    }]);
    expect(JSON.stringify(page)).not.toContain("caption-canary");
    expect(JSON.stringify(page)).not.toContain("private description");
    const caption = await edit(alice, asset.parent, revision, "new caption");
    await alice.as.mutation(api.threads.edit_thread_message, caption);
    expect((await t.run(ctx => getByUuid(ctx, "thread_messages", asset.parent)))?.body_revision).toBe(caption.p_body_revision);
  });

  test("view-once media stays out of subscriptions and disallows downgraded or changed routes", async () => {
    const pair = await encryptedPair();
    const { alice, bob, coupleId } = pair;
    const asset = await attachment(pair);
    const operation = op();
    const proof = await sendProof(alice, `couple:${coupleId}`, operation.p_client_operation_id, "", "", [asset.id], true, asset.parent);
    const args = { ...operation, p_couple_id: coupleId, p_media_asset_ids: [asset.id], p_body: null, p_view_once: true };
    await expect(alice.as.mutation(api.threads.create_couple_thread_with_message, args)).rejects.toThrow();
    await expect(alice.as.mutation(api.threads.create_couple_thread_with_message, {
      ...args, p_message_auth: proof, p_view_once: false,
    })).rejects.toThrow();
    const send = () => alice.as.mutation(api.threads.create_couple_thread_with_message, { ...args, p_message_auth: proof });
    const [{ thread_id }] = await send();
    for (const user of [alice, bob]) {
      const page = await user.as.query(api.threads.get_thread_messages, { p_thread_id: thread_id, p_limit: 10 });
      expect(page.messages).toMatchObject([{
        view_once: "unopened", media: [{ media_asset_id: asset.id, accessibility_text: null }],
      }]);
      expect(JSON.stringify(page)).not.toContain(asset.descriptor);
      expect(JSON.stringify(page)).not.toContain(asset.description);
    }
    await revoke(pair);
    await expect(send()).rejects.toThrow();
  });
});
