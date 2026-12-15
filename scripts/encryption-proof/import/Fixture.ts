import { api } from "../../../backend/convex/_generated/api";
import { currentQuestionFor, seedCatalog } from "../../../backend/convex/daily.setup";
import { newUuid } from "../../../backend/convex/lib/ids";
import { nowIso } from "../../../backend/convex/lib/time";
import { op } from "../../../backend/convex/media.testing";
import { createCouple, newTest } from "../../../backend/convex/test.setup";

/** Older clients wrote these rows before either vault was created. */
export async function fixture() {
  const t = newTest({ enforceLimits: true });
  const { first, second, coupleId } = await createCouple(t);
  const owner = first.userId;
  const partner = second.userId;
  const thread = newUuid();
  const answer = newUuid();
  const letter = newUuid();
  const marker = newUuid();
  const note = "not-my-note-" + newUuid();
  const member = { couple_id: coupleId, user_id: owner };
  const dates = { created_at: "2026-02-03T15:11:00.000Z", updated_at: "2026-02-03T15:12:00.000Z" };
  const edited = { ...dates, couple_id: coupleId, created_by_user_id: partner, last_edited_by_user_id: owner };
  await seedCatalog(t, [{ key: "interop", kinds: ["text", "partner_choice"] }]);
  await first.as.mutation(api.daily.start_daily_challenge_snapshot, op());
  const question = await currentQuestionFor(t, owner);
  await first.as.mutation(api.daily.submit_daily_answer, {
    ...op(), p_instance_id: question.id,
    p_payload: { answer_id: answer, text: "daily-" + marker, partner_choice_user_id: partner },
  });
  await first.as.mutation(api.letters.send_letter, {
    ...op(), p_letter_id: letter, p_body: "letter-" + marker, p_template_key: "miss_you", p_delivery_kind: "now",
  });
  await t.run(async ctx => {
    const profile = await ctx.db.query("profiles").withIndex("by_user_id", q => q.eq("user_id", owner)).unique();
    const membership = await ctx.db.query("couple_members")
      .withIndex("by_couple_id_user_id", q => q.eq("couple_id", coupleId).eq("user_id", owner)).unique();
    if (!profile || !membership) throw new Error("missing fixtures");
    await ctx.db.patch(profile._id, { display_name: "Åse Ek" });
    await ctx.db.patch(membership._id, { partner_nickname: "Søtnos" });
    await ctx.db.insert("couple_notes", { ...member, text: "note-" + marker, created_at: nowIso() });
    await ctx.db.insert("couple_notes", { ...member, user_id: partner, text: note, created_at: nowIso() });
    await ctx.db.insert("first_day_drafts", {
      ...dates, user_id: owner, question_version_id: question.question_version_id,
      answer: { body: "draft-" + marker, answered_at: dates.created_at },
    });
    await ctx.db.insert("piccante_games", {
      id: newUuid(), couple_id: coupleId, version: 3, wins_by_user: {}, games_finished: 0,
      turn_started_at: dates.updated_at, ...dates,
      state: {
        game_number: 1, starter_user_id: owner, partner_user_id: partner, size: 3, phase: "biting",
        turn_user_id: partner, started_at: dates.created_at, bites: [], sniffs: [],
        chilis: [
          { user_id: owner, tile: 6, note: "chili-" + marker },
          { user_id: partner, tile: 2, note },
        ],
      },
    });
    const memory = newUuid();
    await ctx.db.insert("memories", {
      ...edited, id: memory, title: "memory-" + marker, memory_date: "2026-02-03", revision: 5,
      place: { name: "Førde", latitude: 61.45, longitude: 5.85, country_code: "NO" }, moderation_status: "visible",
    });
    await ctx.db.insert("memory_notes", {
      ...dates, id: newUuid(), memory_id: memory, user_id: owner, body: "diary-" + marker,
      moderation_status: "visible", revision: 3,
    });
    const messages = Array.from({ length: 14 }, () => newUuid());
    await ctx.db.insert("conversation_threads", {
      ...dates, id: thread, couple_id: coupleId, created_by_user_id: partner, kind: "couple",
      moderation_status: "visible", counted_message_id: messages.at(-1), unread_for_user_id: partner,
    });
    for (const [index, id] of messages.entries()) {
      const created_at = new Date(Date.parse(dates.created_at) + index * 1000).toISOString();
      await ctx.db.insert("thread_messages", {
        ...dates, created_at, id, thread_id: thread, couple_id: coupleId, sender_user_id: owner,
        body: "chat-" + index + "-" + marker, moderation_status: "visible",
      });
    }
    await ctx.db.insert("reactions", {
      ...dates, ...member, target_kind: "thread_message", target_id: messages[0], emoji: "💛",
    });
    await ctx.db.insert("countdowns", {
      ...edited, id: newUuid(), title: "❤️" + marker, target_date: "2030-01-01",
    });
    await ctx.db.insert("visits", {
      ...edited, id: newUuid(), start_date: "2026-02-03", end_date: "2026-02-08", together_from: "2026-02-03",
      first_day_set_at: dates.created_at, place: { name: "visit-" + marker, latitude: 61, longitude: 6 },
    });
    await ctx.db.insert("together_list_items", {
      ...dates, id: newUuid(), couple_id: coupleId, added_by_user_id: owner, last_edited_by_user_id: partner,
      done_by_user_id: partner, done_at: dates.updated_at, title: "done-" + marker,
    });
    await ctx.db.insert("call_plans", {
      ...dates, id: newUuid(), couple_id: coupleId, created_by_user_id: partner, saved_by_user_id: owner, revision: 4,
      repeat: "weekly", weekday: 3, local_time: "17:00", time_zone_id: "Europe/Oslo", skipped_dates: [],
      title: "☎️" + marker,
    });
  });
  return {
    t, first, second, note,
    setup: { owner, partner, marker, thread, answer, letter, couple: coupleId, instance: question.id, question: question.question_id },
  };
}
