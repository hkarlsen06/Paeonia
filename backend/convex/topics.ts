import { readerMutation, readerQuery } from "./lib/protectedReader";
import { v } from "convex/values";
import type { Doc } from "./_generated/dataModel";
import { internalMutation, query } from "./_generated/server";
import { mutation } from "./lib/functions";
import { getCurrentEntitledCoupleId, listActiveMembers } from "./lib/access";
import { assertNoPendingAccountDeletion } from "./lib/accountDeletion";
import { requireUserId } from "./lib/auth";
import { runClientOperation } from "./lib/clientOperations";
import { getOrCreateCoupleDayAt } from "./lib/coupleDays";
import { verifyAnswerProtection } from "./lib/dailyAnswerProtection";
import {
  assertAnswerPayloadShape,
  detailRow,
  insertDailyAnswer,
  parseAnswerPayload,
  type DailyAnswerDetailRow,
} from "./lib/dailyAnswers";
import {
  addSeenStates,
  instanceDay,
  QuestionContentReader,
  questionRow,
  type DailyQuestionRow,
} from "./lib/dailyQuestions";
import { getByUuid } from "./lib/db";
import { fail } from "./lib/errors";
import { timestampArg, uuidArg } from "./lib/ids";
import { queueOldMediaAssetIfOrphaned } from "./lib/mediaOrphans";
import { deleteOwnPrivateTopicAnswers } from "./lib/privateTopics";
import { findProfile, updateProfile } from "./lib/profiles";
import { applyCoupleActivity } from "./lib/streaks";
import {
  activeTopics,
  hasPrivateTopicsConsent,
  queueTopicPush,
  requireActiveTopic,
  skippedQuestionIds,
  skipRow,
  topicInstanceFor,
  topicOfQuestion,
  topicQuestionContent,
  topicStates,
  topicSummary,
  type TopicSummary,
} from "./lib/topics";
import { nowIso } from "./lib/time";

/** Question topics. See `lib/topics.ts` for how a topic question is stored. */

const nullableString = v.optional(v.union(v.null(), v.string()));

type TopicQuestionRow = {
  question_id: string;
  question_key: string;
  question_version_id: string;
  sort_order: number;
  prompt_en: string;
  short_prompt_en: string;
  prompt_nb: string;
  short_prompt_nb: string;
  answer_kinds: string[];
  option_a_en: string | null;
  option_b_en: string | null;
  option_a_nb: string | null;
  option_b_nb: string | null;
  is_skipped: boolean;
  /** The started question, shaped like a daily question row. Null before anyone answered it. */
  row: DailyQuestionRow | null;
};

/**
 * The shelf: every topic the couple can see, with its counts, and whether the viewer said yes to
 * answering private topics. The app asks before it opens one.
 */
export const get_topics_overview = query({
  args: {},
  handler: async (ctx): Promise<{ topics: TopicSummary[]; private_topics_consented: boolean }> => {
    const userId = await requireUserId(ctx);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const [skipped, active, consented] = await Promise.all([
      skippedQuestionIds(ctx, coupleId),
      activeTopics(ctx),
      hasPrivateTopicsConsent(ctx, userId),
    ]);
    const topics = await Promise.all(
      active.map(async (topic) => topicSummary(topic, skipped, await topicStates(ctx, topic, coupleId, userId, skipped))),
    );
    return { topics, private_topics_consented: consented };
  },
});

/** One topic's questions, with the started ones as daily-shaped rows and their answers under the reveal rule. */
export const get_topic = readerQuery("topics:get_topic", {
  args: { p_topic_key: v.string() },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const topic = await requireActiveTopic(ctx, args.p_topic_key);
    const [skipped, states] = await Promise.all([
      skippedQuestionIds(ctx, coupleId),
      topicStates(ctx, topic, coupleId, userId),
    ]);
    // A started question keeps the version it was answered under, which is the catalog's unless a sync is mid-way.
    const reader = new QuestionContentReader(ctx);
    const dayPromises = new Map<string, Promise<Doc<"couple_days"> | null>>();
    const loadDay = (instance: Doc<"daily_question_instances">) => {
      const dayId = instance.couple_day_id ?? instance.started_couple_day_id;
      if (dayId === undefined) return Promise.resolve(null);
      let pending = dayPromises.get(dayId);
      if (!pending) {
        pending = instanceDay(ctx, instance);
        dayPromises.set(dayId, pending);
      }
      return pending;
    };
    const assembled = await Promise.all(
      topic.questions.map(async (question) => {
        let row: DailyQuestionRow | null = null;
        let details: DailyAnswerDetailRow[] = [];
        const state = states.get(question.question_id);
        if (state) {
          const { instance, answers, own, partner } = state;
          const [day, instanceContent] = await Promise.all([
            loadDay(instance),
            instance.question_version_id === question.question_version_id
              ? Promise.resolve(topicQuestionContent(question))
              : reader.get(instance.question_version_id),
          ]);
          if (day && instanceContent) {
            row = questionRow(day, instance, instanceContent, own, partner, own !== null && partner !== null, false);
            row.topic_key = topic.key;
            // A couple answers a topic question once, so its one round is the whole chat.
            row.earlier_round_count = 0;
            row.latest_earlier_round_local_date = null;
            row.chat_available = own !== null && partner !== null;
            details = await Promise.all(
              answers.map((answer) => detailRow(ctx, userId, day, instance, answer, answer.user_id === userId || own !== null)),
            );
          }
        }
        return {
          row,
          details,
          questionRow: {
            question_id: question.question_id,
            question_key: question.question_key,
            question_version_id: question.question_version_id,
            sort_order: question.sort_order,
            prompt_en: question.prompt_en,
            short_prompt_en: question.short_prompt_en,
            prompt_nb: question.prompt_nb,
            short_prompt_nb: question.short_prompt_nb,
            answer_kinds: question.answer_kinds,
            option_a_en: question.option_a_en ?? null,
            option_b_en: question.option_b_en ?? null,
            option_a_nb: question.option_a_nb ?? null,
            option_b_nb: question.option_b_nb ?? null,
            is_skipped: skipped.has(question.question_id),
            row,
          } satisfies TopicQuestionRow,
        };
      }),
    );
    const startedRows = assembled.map((item) => item.row).filter((row): row is DailyQuestionRow => row !== null);
    const answerDetails = assembled.flatMap((item) => item.details);
    const questions = assembled.map((item) => item.questionRow);
    await addSeenStates(ctx, userId, startedRows);
    return {
      topic: topicSummary(topic, skipped, states),
      questions,
      answer_details: answerDetails,
    };
  },
});

/** An active topic question and its topic. */
async function requireTopicQuestion(ctx: Parameters<typeof topicOfQuestion>[0], questionId: string) {
  const question = await getByUuid(ctx, "questions", questionId);
  const topic = await topicOfQuestion(ctx, questionId);
  if (!question || question.status !== "active" || !topic || topic.status !== "active") {
    return fail("22023", "topic question was not found");
  }
  return { question, topic };
}

/**
 * Answers a topic question. The first answer starts the question with `p_instance_id`. A partner who
 * answers later joins the same instance, so the returned `instance_id` can differ from the one sent.
 * An answer in a private topic needs the person's yes (`set_private_topics_consent`) and fails with
 * `23514` without it. The app treats that code as final and puts the answer back in the composer.
 */
export const submit_topic_answer = readerMutation("topics:submit_topic_answer", {
  args: {
    p_question_id: v.string(),
    p_instance_id: v.string(),
    p_payload: v.any(),
    p_client_operation_id: v.string(),
    p_client_id: v.string(),
    p_client_sequence: v.number(),
    p_local_created_at: nullableString,
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const questionId = uuidArg(args.p_question_id);
    const instanceId = uuidArg(args.p_instance_id);
    if (args.p_local_created_at === null || args.p_local_created_at === undefined) {
      return fail("23514", "daily operation timestamp is required");
    }
    const localCreatedAt = timestampArg(args.p_local_created_at);
    const body = assertAnswerPayloadShape(args.p_payload);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const revision = uuidArg(args.p_client_operation_id);
    const protection = await verifyAnswerProtection(ctx, userId, body, revision, { questionId });
    return await runClientOperation(
      ctx,
      userId,
      {
        client_operation_id: revision,
        client_id: uuidArg(args.p_client_id),
        client_sequence: args.p_client_sequence,
        local_created_at: localCreatedAt,
        operation_kind: "submit_topic_answer",
        idempotency_scope: "daily_challenges",
        request: { kind: "submit_topic_answer", question_id: questionId, instance_id: instanceId, payload: args.p_payload },
      },
      async () => {
        const { topic } = await requireTopicQuestion(ctx, questionId);
        if (topic.private === true && !(await hasPrivateTopicsConsent(ctx, userId))) {
          return fail("23514", "private topics consent is required");
        }
        const now = nowIso();
        const dayId = await getOrCreateCoupleDayAt(ctx, coupleId, now);
        let instance = await topicInstanceFor(ctx, coupleId, questionId);
        if (!instance) {
          if (await getByUuid(ctx, "daily_question_instances", instanceId)) {
            return fail("23505", "daily_question_instances_pkey");
          }
          const version = await ctx.db
            .query("question_versions")
            .withIndex("by_question_id_status", (q) => q.eq("question_id", questionId).eq("status", "active"))
            .first();
          if (!version) return fail("22023", "topic question was not found");
          await ctx.db.insert("daily_question_instances", {
            id: instanceId,
            couple_id: coupleId,
            question_id: questionId,
            question_version_id: version.id,
            status: "active",
            topic_collection_id: topic.id,
            started_couple_day_id: dayId,
            created_at: now,
          });
          instance = (await getByUuid(ctx, "daily_question_instances", instanceId))!;
        }
        const parsed = await parseAnswerPayload(ctx, userId, instance, body, protection);
        await insertDailyAnswer(ctx, { userId, instance, ...parsed, notifyPartner: false, answeredAt: now });
        // Answering a question the couple put aside brings it back.
        const skip = await skipRow(ctx, coupleId, questionId);
        if (skip) await ctx.db.delete(skip._id);
        await applyCoupleActivity(ctx, {
          couple_id: coupleId,
          user_id: userId,
          couple_day_id: dayId,
          activity_kind: "topic_answer_submitted",
          occurred_at: now,
          dedupe_key: `topic_answer_submitted:${parsed.answerId}`,
          metadata: { source: "topic" },
        });
        for (const member of await listActiveMembers(ctx, coupleId)) {
          if (member.user_id !== userId) await queueTopicPush(ctx, coupleId, userId, member.user_id);
        }
        return { answer_id: parsed.answerId, instance_id: instance.id };
      },
    );
  },
});

/** Puts a topic question aside for the couple, or brings it back. Nobody is told who did it. */
export const set_topic_question_skipped = mutation({
  args: { p_question_id: v.string(), p_skipped: v.boolean() },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const questionId = uuidArg(args.p_question_id);
    await requireTopicQuestion(ctx, questionId);
    const existing = await skipRow(ctx, coupleId, questionId);
    if (args.p_skipped && !existing) {
      await ctx.db.insert("topic_question_skips", { couple_id: coupleId, question_id: questionId, skipped_at: nowIso() });
    } else if (!args.p_skipped && existing) {
      await ctx.db.delete(existing._id);
    }
    return null;
  },
});


/**
 * Whether the caller said yes to answering private topics, and what those topics are called. The
 * paywall's privacy sheet reads it to offer taking the yes back, so it needs no couple and no
 * subscription.
 */
export const get_own_private_topics_consent = query({
  args: {},
  handler: async (ctx) => {
    const userId = await requireUserId(ctx);
    const privateTopics = (await activeTopics(ctx)).filter((topic) => topic.private);
    return {
      private_topics_consented: await hasPrivateTopicsConsent(ctx, userId),
      topics: privateTopics.map((topic) => ({ title_en: topic.title_en, title_nb: topic.title_nb })),
    };
  },
});

/**
 * Saves the person's yes to answering private topics such as Flirt, or takes it back. `p_notice`
 * names the version of the question and the privacy policy they saw. Taking it back deletes what
 * they wrote in private topics (`deleteOwnPrivateTopicAnswers`) and needs no couple or
 * subscription, so it always works. A second yes keeps the first one's time.
 */
export const set_private_topics_consent = mutation({
  args: { p_consents: v.boolean(), p_notice: v.string() },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const profile = await findProfile(ctx, userId);
    if (!profile || profile.deleted_at !== undefined) {
      return fail("P0002", "active profile was not found");
    }
    const notice = args.p_notice.trim();
    if (notice.length < 1 || notice.length > 64) {
      return fail("23514", "private topics notice must be 1 to 64 characters");
    }
    if (!args.p_consents) {
      await deleteOwnPrivateTopicAnswers(ctx, userId);
      if (profile.private_topics_consent_at !== undefined) {
        await updateProfile(ctx, profile, { private_topics_consent_at: undefined, private_topics_consent_notice: undefined });
      }
    } else if (profile.private_topics_consent_at === undefined) {
      await assertNoPendingAccountDeletion(ctx, userId);
      await updateProfile(ctx, profile, { private_topics_consent_at: nowIso(), private_topics_consent_notice: notice });
    }
    return { private_topics_consented: args.p_consents };
  },
});

export const queue_withdrawn_chat_media = internalMutation({
  args: { asset_ids: v.array(v.string()) },
  handler: async (ctx, { asset_ids }) => queueOldMediaAssetIfOrphaned(ctx, ...asset_ids),
});
