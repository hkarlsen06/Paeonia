import { internal } from "../_generated/api";
import { deleteAnswer } from "./dailyAnswers";
import { dailyQuestionThreadLink } from "./dailyQuestionRounds";
import type { WriterCtx } from "./db";
import { getFavorite } from "./favoriteRows";
import type { FavoriteKind } from "./favorites";
import { queueOldMediaAssetIfOrphaned } from "./mediaOrphans";
import type { ReactionTargetKind } from "./reactions";
import { removeMessageContent } from "./threadSubjects";
import { refreshThreadSummary } from "./threadSummary";

/**
 * Deletes what one person wrote in private topics (`question_collections.private`), in every
 * relationship they have been in, for when they take back their yes (`lib/topics.ts`). That is
 * each of their answers with its parts, and their messages in those questions' chats, which
 * stay as "Message deleted" rows. Their reactions to the partner's answers and messages there go,
 * and so do their favorites of those questions and answers. The marks of who opened whose answer
 * go too, since the pair of answers they were about no longer exists. The partner's answers and
 * messages stay. A question nobody has answered any more is no longer started. Returns how many
 * answers it deleted.
 */
export async function deleteOwnPrivateTopicAnswers(ctx: WriterCtx, userId: string): Promise<number> {
  const topics = (
    await ctx.db
      .query("question_collections")
      .withIndex("by_kind_status", (q) => q.eq("kind", "topic"))
      .collect()
  ).filter((collection) => collection.private === true);
  const memberships = await ctx.db
    .query("couple_members")
    .withIndex("by_user_id_status_couple_id", (q) => q.eq("user_id", userId))
    .collect();

  const mediaAssetIds: string[] = [];
  const chatFiles: string[] = [];
  let deleted = 0;
  for (const { couple_id: coupleId } of memberships) {
    for (const topic of topics) {
      const instances = await ctx.db
        .query("daily_question_instances")
        .withIndex("by_couple_id_topic_collection_id", (q) => q.eq("couple_id", coupleId).eq("topic_collection_id", topic.id))
        .collect();
      for (const instance of instances) {
        await deleteFavorite(ctx, userId, "daily_question", instance.question_id);
        const answers = await ctx.db
          .query("daily_question_answers")
          .withIndex("by_instance_id_user_id", (q) => q.eq("instance_id", instance.id))
          .collect();
        for (const answer of answers) {
          if (answer.user_id !== userId) {
            await deleteReaction(ctx, userId, "daily_answer", answer.id);
            await deleteFavorite(ctx, userId, "daily_answer", answer.id);
            continue;
          }
          mediaAssetIds.push(...(await deleteAnswer(ctx, coupleId, answer)));
          deleted += 1;
          for (const seen of await ctx.db
            .query("daily_answer_seen_states")
            .withIndex("by_instance_id_user_id", (q) => q.eq("instance_id", instance.id))
            .collect()) {
            await ctx.db.delete(seen._id);
          }
        }

        const chat = await dailyQuestionThreadLink(ctx, coupleId, instance.question_id);
        if (chat) {
          let changed = false;
          for await (const message of ctx.db
            .query("thread_messages")
            .withIndex("by_thread_id_created_at_id", (q) => q.eq("thread_id", chat.thread_id))) {
            if (message.sender_user_id !== userId) await deleteReaction(ctx, userId, "thread_message", message.id);
            else if (message.deleted_at === undefined) {
              chatFiles.push(...await removeMessageContent(ctx, message));
              changed = true;
            }
          }
          if (changed) await refreshThreadSummary(ctx, chat.thread_id);
        }
        const answerLeft = await ctx.db
          .query("daily_question_answers")
          .withIndex("by_instance_id_user_id", (q) => q.eq("instance_id", instance.id))
          .first();
        if (!answerLeft) await ctx.db.delete(instance._id);
      }
    }
  }
  // After the last write, so each file is judged by what still shows it.
  await queueOldMediaAssetIfOrphaned(ctx, ...mediaAssetIds);
  // Message tombstones already block links and exports. Check only the files
  // detached by this withdrawal, even if the person answers again right away.
  const pageSize = 40;
  for (let start = 0; start < chatFiles.length; start += pageSize) {
    await ctx.scheduler.runAfter(1000 * (start / pageSize), internal.topics.queue_withdrawn_chat_media, {
      asset_ids: chatFiles.slice(start, start + pageSize),
    });
  }
  return deleted;
}

async function deleteReaction(ctx: WriterCtx, userId: string, kind: ReactionTargetKind, targetId: string): Promise<void> {
  const row = await ctx.db
    .query("reactions")
    .withIndex("by_target_kind_target_id_user_id", (q) => q.eq("target_kind", kind).eq("target_id", targetId).eq("user_id", userId))
    .unique();
  if (row) await ctx.db.delete(row._id);
}

async function deleteFavorite(ctx: WriterCtx, userId: string, kind: FavoriteKind, targetId: string): Promise<void> {
  const row = await getFavorite(ctx, userId, kind, targetId);
  if (row) await ctx.db.delete(row._id);
}
