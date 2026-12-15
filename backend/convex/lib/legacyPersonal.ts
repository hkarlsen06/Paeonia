import type { Doc } from "../_generated/dataModel";
import { isLive, isVisibleAnswer, visibleAnswersOf } from "./dailyQuestions";
import { getByUuid, type ReaderCtx } from "./db";
import { activeImportCouple, field, importPage, noImports, unsupportedImport, type LegacySource } from "./legacySource";
import { isUsableMediaAsset } from "./mediaAssetState";
import { isReactionEmoji } from "./reactions";
import { btrim, charLength, collapseWhitespace } from "./text";
import { memoryShowsChat, subjectShowsChat } from "./threadSummary";
import { isChatSubjectAvailable, subjectOfThread } from "./threadSubjects";

function nameValue(raw: string, limit: number): string | null {
  const text = collapseWhitespace(raw);
  return !text || text.startsWith("p1.") || charLength(text) > limit || /\p{Cc}/u.test(text) ? null : text;
}

// The old server allowed more graphemes than the device renderer. Do not truncate a user's note.
function storyText(value: string, limit: number): boolean {
  if (!value || value.trimStart().startsWith("p1.") || charLength(value) > 2 * limit) return false;
  if (charLength(value) <= limit) return true;
  if (typeof Intl.Segmenter !== "function") return false;
  return [...new Intl.Segmenter("en", { granularity: "grapheme" }).segment(value)].length <= limit;
}

async function visibleStory(ctx: ReaderCtx, row: Doc<"stories">, coupleId: string): Promise<boolean> {
  if (row.couple_id !== coupleId || row.deleted_at) return false;
  const asset = await getByUuid(ctx, "media_assets", row.media_asset_id);
  return !!asset && asset.owner_user_id === row.author_user_id && asset.couple_id === row.couple_id &&
    asset.reserved_parent_kind === "story" && asset.reserved_parent_id === row.id &&
    asset.upload_purpose === "story_photo" && isUsableMediaAsset(asset);
}

async function visibleMessage(ctx: ReaderCtx, row: Doc<"thread_messages">, coupleId: string): Promise<boolean> {
  if (row.couple_id !== coupleId || row.deleted_at || row.moderation_status !== "visible" ||
      row.view_once !== undefined || row.view_once_opened_at || row.view_once_expires_at) return false;
  const thread = await getByUuid(ctx, "conversation_threads", row.thread_id);
  if (!thread || thread.couple_id !== coupleId || thread.deleted_at || thread.moderation_status !== "visible") return false;
  if (thread.kind === "game" || thread.kind === "story") {
    const subject = await subjectOfThread(ctx, thread);
    if (!subject) return false;
    if (subject.kind === "story") {
      const story = await getByUuid(ctx, "stories", subject.id);
      return !!story && visibleStory(ctx, story, coupleId);
    }
    return isChatSubjectAvailable(ctx, coupleId, subject);
  }
  return subjectShowsChat(ctx, thread);
}

/** Re-check the target even for a reaction we own. This is independent of billing or permission to send a new reaction. */
async function visibleTarget(ctx: ReaderCtx, row: Doc<"reactions">): Promise<boolean> {
  const { target_id: id, couple_id: couple } = row;
  switch (row.target_kind) {
    case "daily_answer": {
      const answer = await getByUuid(ctx, "daily_question_answers", id);
      if (!isVisibleAnswer(answer)) return false;
      const instance = await getByUuid(ctx, "daily_question_instances", answer.instance_id);
      return !!instance && instance.couple_id === couple && isLive(instance) &&
        (await visibleAnswersOf(ctx, instance.id)).some(own => own.user_id === row.user_id);
    }
    case "thread_message": {
      const message = await getByUuid(ctx, "thread_messages", id);
      return !!message && !message.call && !message.talk && visibleMessage(ctx, message, couple);
    }
    case "memory":
      return memoryShowsChat(await getByUuid(ctx, "memories", id), couple);
    case "story": {
      const story = await getByUuid(ctx, "stories", id);
      return !!story && visibleStory(ctx, story, couple);
    }
    case "widget_drawing": {
      const drawing = await getByUuid(ctx, "widget_drawing_revisions", id);
      if (!drawing || drawing.deleted_at || drawing.moderation_status !== "visible") return false;
      const canvas = await getByUuid(ctx, "widget_canvases", drawing.canvas_id);
      return !!canvas && !canvas.deleted_at && canvas.couple_id === couple;
    }
    case "draw_and_guess_round": {
      const move = await getByUuid(ctx, "game_moves", id);
      return !!move && move.couple_id === couple && (move.state === "solved" || move.state === "missed");
    }
    case "exquisite_corpse_figure": {
      const figure = await getByUuid(ctx, "exquisite_corpse_figures", id);
      return !!figure && figure.couple_id === couple && !!figure.finished_at;
    }
    case "story_chain_story": {
      const story = await getByUuid(ctx, "story_chain_stories", id);
      return !!story && story.couple_id === couple && story.state === "finished";
    }
  }
}

export const personalSources = {
  profiles: {
    async scan(ctx, scope, cursor) {
      return importPage(await ctx.db.query("profiles").withIndex("by_user_id", q => q.eq("user_id", scope.userId))
        .paginate({ numItems: 12, cursor }));
    },
    async read(ctx, scope, id, revision) {
      const key = ctx.db.normalizeId("profiles", id);
      const row = key && await ctx.db.get(key);
      if (!row || row.user_id !== scope.userId || row.deleted_at || row.moderation_status !== "visible" ||
          row.display_name === undefined) return null;
      const name = nameValue(row.display_name, 80);
      if (!name || row.name_revision || row.sealed_display_name || row.shared_display_name) return unsupportedImport;
      const user = await getByUuid(ctx, "users", scope.userId);
      if (!user) return null;
      // Only the chosen value is imported. A provider claim is neither an override nor a second name to publish.
      return {
        fields: [field("profile_name", row.user_id, revision, name, 320, "p")],
        apply: async (write, [sealed_display_name]) => {
          await write.db.patch(row._id, { sealed_display_name, display_name: undefined, name_revision: revision });
          if (user.claim_display_name !== undefined) await write.db.patch(user._id, { claim_display_name: undefined });
        },
      };
    },
  },
  couple_members: {
    async scan(ctx, scope, cursor) {
      const couple = scope.coupleId;
      if (!couple || !scope.partnerId) return noImports;
      return importPage(await ctx.db.query("couple_members")
        .withIndex("by_couple_id_user_id", q => q.eq("couple_id", couple).eq("user_id", scope.userId))
        .paginate({ numItems: 12, cursor }));
    },
    async read(ctx, scope, id, revision) {
      const key = ctx.db.normalizeId("couple_members", id);
      const row = key && await ctx.db.get(key);
      if (!row || row.user_id !== scope.userId || row.status !== "active" || row.left_at ||
          row.partner_nickname === undefined || (row.nickname_revision && row.partner_nickname.startsWith("p1.")) ||
          !await activeImportCouple(ctx, scope, row.couple_id)) return null;
      const name = nameValue(row.partner_nickname, 30);
      if (!name || row.nickname_revision) return unsupportedImport;
      return {
        fields: [field("partner_nickname", row.couple_id, revision, name, 120, "p")],
        apply: (write, [partner_nickname]) => write.db.patch(row._id, { partner_nickname, nickname_revision: revision }),
      };
    },
  },
  thread_messages: {
    async scan(ctx, scope, cursor) {
      if (!scope.coupleId || !scope.partnerId) return noImports;
      return importPage(await ctx.db.query("thread_messages")
        .withIndex("by_sender_user_id_created_at", q => q.eq("sender_user_id", scope.userId)).paginate({ numItems: 12, cursor }));
    },
    async read(ctx, scope, id, revision) {
      const key = ctx.db.normalizeId("thread_messages", id);
      const row = key && await ctx.db.get(key);
      if (!row || row.sender_user_id !== scope.userId || row.body === undefined || row.call || row.talk ||
          !await activeImportCouple(ctx, scope, row.couple_id) || !await visibleMessage(ctx, row, row.couple_id)) return null;
      const body = btrim(row.body);
      if (!body || body.startsWith("p1.") || row.sealed_body || row.body_revision || charLength(body) > 4000) {
        return unsupportedImport;
      }
      // Import the existing row in place. The send path would bump unread state, emit a push,
      // and turn a historical import into a new message signed by this installation.
      return {
        fields: [field("thread_body", row.id, revision, body, 16_000)],
        apply: (write, [sealed_body]) => write.db.patch(row._id, { body: undefined, sealed_body, body_revision: revision }),
      };
    },
  },
  reactions: {
    async scan(ctx, scope, cursor) {
      if (!scope.coupleId || !scope.partnerId) return noImports;
      return importPage(await ctx.db.query("reactions").withIndex("by_user_id", q => q.eq("user_id", scope.userId))
        .paginate({ numItems: 12, cursor }));
    },
    async read(ctx, scope, id, revision) {
      const key = ctx.db.normalizeId("reactions", id);
      const row = key && await ctx.db.get(key);
      if (!row || row.user_id !== scope.userId || row.emoji === undefined || (row.emoji_revision && row.emoji.startsWith("p1.")) ||
          !await activeImportCouple(ctx, scope, row.couple_id) || !await visibleTarget(ctx, row)) return null;
      const emoji = row.emoji.trim();
      if (row.emoji_revision || !isReactionEmoji(emoji)) return unsupportedImport;
      return {
        fields: [field("reaction", row.target_kind + ":" + row.target_id, revision, emoji, 96)],
        apply: (write, [emoji]) => write.db.patch(row._id, { emoji, emoji_revision: revision }),
      };
    },
  },
  couple_notes: {
    async scan(ctx, scope, cursor) {
      const couple = scope.coupleId;
      if (!couple || !scope.partnerId) return noImports;
      return importPage(await ctx.db.query("couple_notes")
        .withIndex("by_couple_id_user_id", q => q.eq("couple_id", couple).eq("user_id", scope.userId))
        .paginate({ numItems: 12, cursor }));
    },
    async read(ctx, scope, id, revision) {
      const key = ctx.db.normalizeId("couple_notes", id);
      const row = key && await ctx.db.get(key);
      if (!row || row.user_id !== scope.userId || (row.text_revision && row.text.startsWith("p1.")) ||
          !(Date.parse(row.created_at) > Date.now() - 24 * 3_600_000) ||
          !await activeImportCouple(ctx, scope, row.couple_id)) return null;
      const value = row.text.trim();
      if (row.text_revision || !storyText(value, 60)) return unsupportedImport;
      return {
        fields: [field("note", row.user_id, revision, value, 480)],
        apply: (write, [text]) => write.db.patch(row._id, { text, text_revision: revision }),
      };
    },
  },
  stories: {
    async scan(ctx, scope, cursor) {
      const couple = scope.coupleId;
      if (!couple || !scope.partnerId) return noImports;
      return importPage(await ctx.db.query("stories")
        .withIndex("by_couple_id_deleted_at", q => q.eq("couple_id", couple).eq("deleted_at", undefined))
        .paginate({ numItems: 12, cursor }));
    },
    async read(ctx, scope, id, revision) {
      const key = ctx.db.normalizeId("stories", id);
      const row = key && await ctx.db.get(key);
      if (!row || row.author_user_id !== scope.userId || row.caption === undefined ||
          (row.caption_revision && row.caption.startsWith("p1.")) ||
          !await activeImportCouple(ctx, scope, row.couple_id) || !await visibleStory(ctx, row, row.couple_id)) return null;
      const value = row.caption.trim();
      if (row.caption_revision || !storyText(value, 100)) return unsupportedImport;
      return {
        fields: [field("story_caption", row.id, revision, value, 800)],
        apply: (write, [caption]) => write.db.patch(row._id, { caption, caption_revision: revision }),
      };
    },
  },
} satisfies Record<string, LegacySource>;
