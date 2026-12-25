import type { Doc } from "../_generated/dataModel";
import { QuestionContentReader, visibleAnswersOf } from "./dailyQuestions";
import type { ReaderCtx } from "./db";
import { getByUuid } from "./db";
import { reactionsOf } from "./reactions";
import { canReadMediaAsset } from "./mediaAssets";
import { authorizedMediaReference } from "./mediaEncryption";
import { isUsableMediaAsset } from "./mediaAssetState";
import { locationAskOfMessage } from "./locationAsk";
import { talkOfMessage } from "./talk";

const MAX_CALL_CARD_PHOTOS = 3;

/**
 * What a call left in the chat (`lib/calls.ts`) as `viewerUserId` reads it, or null for a message.
 * `end` says why a missed call's ring stopped. The row's sender is the caller, who gets null, so a
 * decline looks to them like a ring that ran out. `asleep` says a completed call ended by itself in
 * sleep mode. Reads no other tables, so `get_conversation_threads`
 * makes no extra reads for it.
 */
export function callOfMessage(message: Doc<"thread_messages">, viewerUserId: string) {
  if (!message.call) return null;
  return {
    outcome: message.call.outcome,
    duration_seconds: message.call.duration_seconds ?? null,
    end: message.sender_user_id === viewerUserId ? null : message.call.end ?? null,
    is_video: message.call.is_video === true,
    asleep: message.call.asleep === true,
  };
}

type CallMessageSummary = NonNullable<ReturnType<typeof callOfMessage>>;

export type CallMessageDetail = CallMessageSummary & {
  memory_id?: string;
  photo_media_asset_ids?: string[];
  games?: NonNullable<NonNullable<Doc<"thread_messages">["call"]>["games"]>;
  daily_question?: {
    instance_id: string;
    question_id: string;
    short_prompt_en: string;
    short_prompt_nb: string;
    both_answered: boolean;
  };
};

/**
 * Enriches a completed call row for `get_thread_messages` with up to 3 usable photo asset ids from
 * `memory_media`, the memory id they live in, games played, and the daily question answered during
 * the call. Missed calls and plain completed calls add no extra fields.
 */
async function callDetailOfMessage(
  ctx: ReaderCtx,
  thread: Doc<"conversation_threads">,
  message: Doc<"thread_messages">,
  viewerUserId: string,
  questionReader: QuestionContentReader,
): Promise<CallMessageDetail | null> {
  const base = callOfMessage(message, viewerUserId);
  if (!base || base.outcome !== "completed" || !message.call) return base;

  const photoLinks = ctx.db
    .query("memory_media")
    .withIndex("by_call_id_created_at", (q) => q.eq("call_id", message.id))
    .order("asc");
  let memoryId: string | null = null;
  const photoMediaAssetIds: string[] = [];
  const memoryCache = new Map<string, Doc<"memories"> | null>();
  for await (const link of photoLinks) {
    if (link.deleted_at !== undefined || link.moderation_status !== "visible") continue;
    let memory = memoryCache.get(link.memory_id);
    if (memory === undefined) {
      memory = await getByUuid(ctx, "memories", link.memory_id);
      memoryCache.set(link.memory_id, memory);
    }
    if (
      !memory ||
      memory.couple_id !== thread.couple_id ||
      memory.deleted_at !== undefined ||
      memory.moderation_status !== "visible"
    ) {
      continue;
    }
    const asset = await getByUuid(ctx, "media_assets", link.media_asset_id);
    if (
      !asset ||
      asset.couple_id !== thread.couple_id ||
      asset.media_type !== "image" ||
      asset.reserved_parent_kind !== "memory_media" ||
      asset.reserved_parent_id !== link.id ||
      !isUsableMediaAsset(asset)
    ) {
      continue;
    }
    memoryId ??= memory.id;
    photoMediaAssetIds.push(asset.id);
    if (photoMediaAssetIds.length >= MAX_CALL_CARD_PHOTOS) break;
  }

  let dailyQuestion: CallMessageDetail["daily_question"];
  if (message.call.daily_question_instance_id !== undefined) {
    const instance = await getByUuid(ctx, "daily_question_instances", message.call.daily_question_instance_id);
    if (instance && instance.couple_id === thread.couple_id && instance.status !== "shuffled") {
      const visibleAnswers = await visibleAnswersOf(ctx, instance.id);
      if (visibleAnswers.length > 0) {
        const content = await questionReader.get(instance.question_version_id);
        if (content) {
          dailyQuestion = {
            instance_id: instance.id,
            question_id: instance.question_id,
            short_prompt_en: content.en.short_prompt,
            short_prompt_nb: content.nb.short_prompt,
            both_answered: new Set(visibleAnswers.map((answer) => answer.user_id)).size >= 2,
          };
        }
      }
    }
  }

  const games = message.call.games ?? [];
  return {
    ...base,
    ...(memoryId !== null ? { memory_id: memoryId } : {}),
    ...(photoMediaAssetIds.length > 0 ? { photo_media_asset_ids: photoMediaAssetIds } : {}),
    ...(games.length > 0 ? { games } : {}),
    ...(dailyQuestion !== undefined ? { daily_question: dailyQuestion } : {}),
  };
}

/** The shared safe wire projection for a message page or a merged game timeline, as `viewerUserId` reads it. */
export async function projectThreadMessages(
  ctx: ReaderCtx,
  thread: Doc<"conversation_threads">,
  messages: Doc<"thread_messages">[],
  viewerUserId: string,
) {
  const threadVisible = thread.deleted_at === undefined && thread.moderation_status === "visible";
  const questionReader = new QuestionContentReader(ctx);
  return await Promise.all(
    messages.map(async (message) => {
      // A message its sender took back stays as a bare marker: no text, media or reactions.
      if (threadVisible && message.deleted_at !== undefined && message.moderation_status === "visible") {
        return {
          thread_id: thread.id,
          message_id: message.id,
          sender_user_id: message.sender_user_id,
          body: null,
          reply_to_message_id: null,
          reply_to_answer_id: null,
          reply_to_game_result_source: null,
          created_at: message.created_at,
          edited_at: null,
          deleted_at: message.deleted_at,
          moderation_status: message.moderation_status,
          media_asset_ids: [],
          media: [],
          media_states: [],
          reactions: [],
          call: null,
          talk: null,
          view_once: null,
          saved_by_user_id: null,
          screenshot_at: null,
        };
      }
      const messageVisible = threadVisible && message.deleted_at === undefined && message.moderation_status === "visible";
      // An opened or expired view-once message shows no media, and the link can outlive the open by the save window.
      const mediaGone = message.view_once === "opened" || message.view_once === "expired";
      const [rawLinks, reactions, call] = await Promise.all([
        mediaGone
          ? Promise.resolve([])
          : ctx.db
              .query("thread_message_media")
              .withIndex("by_message_id_sort_order", (q) => q.eq("message_id", message.id))
              .collect(),
        messageVisible ? reactionsOf(ctx, "thread_message", message.id) : Promise.resolve([]),
        messageVisible && message.call
          ? callDetailOfMessage(ctx, thread, message, viewerUserId, questionReader)
          : Promise.resolve(null),
      ]);
      const links = rawLinks.sort((a, b) => a.sort_order - b.sort_order || (a.media_asset_id < b.media_asset_id ? -1 : 1));
      const loadedAssets =
        links.length > 0
          ? await Promise.all(links.map((link) => getByUuid(ctx, "media_assets", link.media_asset_id)))
          : [];
      const mediaAssetIds: string[] = [];
      // The shown attachments with what the app needs to lay them out before downloading.
      const media = [];
      const mediaStates = [];
      for (let i = 0; i < links.length; i += 1) {
        const link = links[i]!;
        const asset = loadedAssets[i] ?? null;
        if (!asset) continue;
        if (
          messageVisible &&
          asset.owner_user_id === message.sender_user_id &&
          asset.couple_id === thread.couple_id &&
          asset.reserved_parent_kind === "thread_message_media" &&
          asset.reserved_parent_id === message.id &&
          isUsableMediaAsset(asset)
        ) {
          // A view-once descriptor belongs only in its separately authorized download, never
          // in a cached message page. The same applies to a description of the single-use photo.
          let reference;
          if (!message.view_once && asset.encrypted_descriptor) {
            if (!(await canReadMediaAsset(ctx, viewerUserId, asset))) continue;
            reference = await authorizedMediaReference(ctx, viewerUserId, asset);
          }
          mediaAssetIds.push(link.media_asset_id);
          media.push({
            media_asset_id: link.media_asset_id,
            media_type: asset.media_type,
            mime_type: asset.mime_type ?? null,
            accessibility_text: message.view_once ? null : asset.accessibility_text ?? null,
            ...(reference ? { encrypted_media: reference } : {}),
            width: asset.width ?? null,
            height: asset.height ?? null,
            duration_ms: asset.duration_ms ?? null,
          });
        }
        mediaStates.push({
          media_asset_id: link.media_asset_id,
          sort_order: link.sort_order,
          asset_deleted_at: asset.deleted_at ?? null,
          asset_moderation_status: asset.moderation_status,
          asset_storage_delete_status: asset.storage_delete_status,
          updated_at: asset.updated_at,
        });
      }
      return {
        thread_id: thread.id,
        message_id: message.id,
        sender_user_id: message.sender_user_id,
        body: messageVisible ? message.sealed_body ?? null : null,
        ...(messageVisible && message.body_revision ? { body_revision: message.body_revision } : {}),
        ...(messageVisible && !mediaGone && message.message_auth ? { message_auth: message.message_auth } : {}),
        reply_to_message_id: message.reply_to_message_id ?? null,
        reply_to_answer_id: message.reply_to_answer_id ?? null,
        reply_to_game_result_source: message.reply_to_game_result_source ?? null,
        created_at: message.created_at,
        edited_at: message.edited_at ?? null,
        deleted_at: message.deleted_at ?? null,
        moderation_status: message.moderation_status,
        media_asset_ids: mediaAssetIds,
        media,
        media_states: mediaStates,
        reactions,
        call,
        talk: messageVisible ? talkOfMessage(message) : null,
        // Only on an ask, so every other row keeps the digest the apps already have.
        ...(messageVisible && message.location_ask ? { location_ask: locationAskOfMessage(message, viewerUserId) } : {}),
        view_once: message.view_once ?? null,
        saved_by_user_id: message.saved_by_user_id ?? null,
        screenshot_at: message.screenshot_at ?? null,
      };
    }),
  );
}
