import type { Doc } from "../_generated/dataModel";
import { sha256Hex } from "./crypto";
import { isTopicInstance, isVisibleAnswer } from "./dailyQuestions";
import { getByUuid, type ReaderCtx } from "./db";
import { sealedHeader } from "./encryption";
import {
  activeImportCouple, field, importPage, noImports, unsupportedImport, type ImportField, type ImportScope, type LegacySource,
} from "./legacySource";
import { MAX_LETTER_BODY_CODE_POINTS } from "./letters";
import { isUsableMediaAsset, MEDIA_DESCRIPTION_MAX_LENGTH } from "./mediaAssetState";
import { charLength } from "./text";
import { hasPrivateTopicsConsent } from "./topics";

type Paired = ImportScope & { coupleId: string; partnerId: string };

function paired(scope: ImportScope): scope is Paired {
  return !!scope.coupleId && !!scope.partnerId && scope.userId !== scope.partnerId;
}

// DailyProtection trims Foundation's whitespacesAndNewlines, which includes U+0085
// and U+200B but not the byte order mark. LetterBody uses JavaScript trim instead.
function answerText(raw: string) {
  return raw.replace(/^[\p{White_Space}\u200b]+|[\p{White_Space}\u200b]+$/gu, "");
}

function representable(value: string, limit = 2_000) {
  return value.length > 0 && !value.startsWith("p1.") && charLength(value) <= limit;
}

// A correction already verified by update_accessibility_text has its own
// revision. Leave that envelope untouched while importing the original answer.
function protectedDescription(value: string, scope: Paired, id: string) {
  try {
    const header = sealedHeader(value);
    return header.kind === "media_description" && header.object === id && header.audience === "g" &&
      header.author === scope.userId && header.couple === scope.coupleId && header.size <= MEDIA_DESCRIPTION_MAX_LENGTH * 4;
  } catch {
    return false;
  }
}

async function answerMedia(ctx: ReaderCtx, scope: Paired, answer: Doc<"daily_question_answers">) {
  const links = await ctx.db.query("daily_answer_media")
    .withIndex("by_answer_id_sort_order", (q) => q.eq("answer_id", answer.id)).take(11);
  if (links.length > 10 || new Set(links.map((link) => link.sort_order)).size !== links.length) return unsupportedImport;
  const ids = new Set<string>();
  for (const link of links) {
    const asset = await getByUuid(ctx, "media_assets", link.media_asset_id);
    if (!asset || !asset.upload_finalized_at || !isUsableMediaAsset(asset) || asset.owner_user_id !== scope.userId ||
        asset.couple_id !== scope.coupleId || asset.reserved_parent_kind !== "daily_answer_media" ||
        asset.reserved_parent_id !== answer.id || asset.bucket !== "couple-media" ||
        !((asset.media_type === "image" && asset.upload_purpose === "daily_answer_media") ||
          (asset.media_type === "voice" && asset.upload_purpose === "voice_note"))) return null;
    ids.add(asset.id.toLowerCase());
  }
  if (ids.size !== links.length) return unsupportedImport;
  return Array.from(ids);
}

const answers: LegacySource = {
  async scan(ctx, scope, cursor) {
    if (!paired(scope)) return noImports;
    return importPage(await ctx.db.query("daily_question_answers")
      .withIndex("by_user_id_created_at", (q) => q.eq("user_id", scope.userId)).paginate({ numItems: 12, cursor }));
  },

  async read(ctx, scope, id, revision) {
    if (!paired(scope)) return null;
    const key = ctx.db.normalizeId("daily_question_answers", id);
    const answer = key && await ctx.db.get(key);
    if (!isVisibleAnswer(answer) || answer.user_id !== scope.userId || answer.answer_revision !== undefined) return null;
    const instance = await getByUuid(ctx, "daily_question_instances", answer.instance_id);
    if (!instance || instance.status !== "active" || !(await activeImportCouple(ctx, scope, instance.couple_id))) return null;
    const topic = isTopicInstance(instance);
    if (topic) {
      const collection = await getByUuid(ctx, "question_collections", instance.topic_collection_id);
      if (!collection || collection.kind !== "topic" ||
          (collection.couple_id !== undefined && collection.couple_id !== scope.coupleId) ||
          (collection.private && !(await hasPrivateTopicsConsent(ctx, scope.userId)))) return null;
    }
    const [texts, choices, options, media] = await Promise.all([
      ctx.db.query("daily_answer_text").withIndex("by_answer_id", q => q.eq("answer_id", answer.id)).take(2),
      ctx.db.query("daily_answer_partner_choice").withIndex("by_answer_id", q => q.eq("answer_id", answer.id)).take(2),
      ctx.db.query("daily_answer_option_choice").withIndex("by_answer_id", q => q.eq("answer_id", answer.id)).take(2),
      answerMedia(ctx, scope, answer),
    ]);
    if (!media) return null;
    if (!Array.isArray(media) || texts.length > 1 || choices.length > 1 || options.length > 1 ||
        answer.sealed_text !== undefined || answer.sealed_partner_choice !== undefined ||
        answer.sealed_option_choice !== undefined) return unsupportedImport;
    const [text] = texts, [choice] = choices, [option] = options;
    const object = `${answer.id}:${topic ? instance.question_id : instance.id}`;
    const fields: ImportField[] = [];
    if (text) {
      if (text.couple_id !== scope.coupleId) return null;
      const body = answerText(text.body);
      if (!representable(body)) return unsupportedImport;
      fields.push(field("daily_text", object, revision, body, 8_000, "g"));
    }
    if (choice) {
      const selected = choice.selected_user_id.toLowerCase();
      if (selected !== scope.userId && selected !== scope.partnerId) return null;
      fields.push(field("daily_partner", object, revision, selected, 36, "g"));
    }
    if (option) fields.push(field("daily_option", object, revision, option.option, 1, "g"));
    if (media.length) {
      // Like submit_daily_answer, verify this proof but persist only the ordered asset links.
      const digest = await sha256Hex(media.join(":"));
      fields.push(field("daily_media", object, `${revision}:${digest}`, "1", 1, "g"));
    }
    const alternative = answer.media_accessibility_text;
    if (alternative !== undefined) {
      if (media.length !== 1) return unsupportedImport;
      if (alternative.startsWith("p1.")) {
        if (!protectedDescription(alternative, scope, answer.id)) return unsupportedImport;
      } else {
        const description = answerText(alternative);
        if (!representable(description, MEDIA_DESCRIPTION_MAX_LENGTH)) return unsupportedImport;
        fields.push(field("media_description", answer.id, revision, description, MEDIA_DESCRIPTION_MAX_LENGTH * 4, "g"));
      }
    }
    if (!fields.length) return unsupportedImport;
    return {
      fields,
      async apply(writer, sealed) {
        const wire = new Map(fields.map(({ kind }, i) => [kind, sealed[i]]));
        await writer.db.patch(answer._id, {
          sealed_text: wire.get("daily_text"), sealed_partner_choice: wire.get("daily_partner"),
          sealed_option_choice: wire.get("daily_option"),
          ...(wire.has("media_description") && { media_accessibility_text: wire.get("media_description") }),
          answer_topic_id: topic ? instance.question_id : undefined, answer_revision: revision,
        });
        // Remove the old searchable text and selection rows in the same transaction.
        for (const part of [text, choice, option]) if (part) await writer.db.delete(part._id);
      },
    };
  },
};

const drafts: LegacySource = {
  async scan(ctx, scope, cursor) {
    return importPage(await ctx.db.query("first_day_drafts")
      .withIndex("by_user_id", q => q.eq("user_id", scope.userId)).paginate({ numItems: 12, cursor }));
  },

  async read(ctx, scope, id, revision) {
    const key = ctx.db.normalizeId("first_day_drafts", id);
    const draft = key && await ctx.db.get(key);
    if (!draft?.answer || draft.user_id !== scope.userId || draft.answer_revision !== undefined) return null;
    if (draft.gift_couple_id !== undefined || draft.gift_partner_id !== undefined ||
        draft.gift_instance_id !== undefined || draft.gift_answer_id !== undefined) {
      if (!paired(scope) || !draft.gift_couple_id || draft.gift_partner_id !== scope.partnerId ||
          !(await activeImportCouple(ctx, scope, draft.gift_couple_id))) return null;
      const instance = await getByUuid(ctx, "daily_question_instances", draft.gift_instance_id);
      if (!instance || !draft.gift_answer_id || instance.status !== "active" || !instance.couple_day_id ||
          instance.couple_id !== scope.coupleId || instance.question_version_id !== draft.question_version_id) return null;
    }
    const body = answerText(draft.answer.body);
    if (!draft.question_version_id || !representable(body)) return unsupportedImport;
    const answeredAt = draft.answer.answered_at;
    return {
      fields: [field("first_day_answer", draft.question_version_id, revision, body, 8_000, "p")],
      async apply(writer, [sealed]) {
        await writer.db.patch(draft._id, { answer: { body: sealed, answered_at: answeredAt }, answer_revision: revision });
      },
    };
  },
};

const letters: LegacySource = {
  async scan(ctx, scope, cursor) {
    if (!paired(scope)) return noImports;
    return importPage(await ctx.db.query("letters")
      .withIndex("by_couple_id_author_user_id_deleted_at_created_at_id", q => q
        .eq("couple_id", scope.coupleId).eq("author_user_id", scope.userId).eq("deleted_at", undefined))
      .paginate({ numItems: 12, cursor }));
  },

  async read(ctx, scope, id, revision) {
    if (!paired(scope)) return null;
    const key = ctx.db.normalizeId("letters", id);
    const letter = key && await ctx.db.get(key);
    if (!letter || letter.author_user_id !== scope.userId ||
        letter.recipient_user_id !== scope.partnerId || letter.deleted_at !== undefined ||
        letter.moderation_status !== "visible" || letter.content_revision !== undefined ||
        !(await activeImportCouple(ctx, scope, letter.couple_id))) return null;
    const body = letter.body?.trim();
    if (!body || !representable(body, MAX_LETTER_BODY_CODE_POINTS) ||
        !letter.template_key || letter.sealed_template !== undefined) return unsupportedImport;
    return {
      fields: [
        field("letter_body", letter.id, revision, body, MAX_LETTER_BODY_CODE_POINTS * 4, "g"),
        field("letter_template", letter.id, revision, letter.template_key.padEnd(16, " "), 16, "g"),
      ],
      async apply(writer, [body, sealed_template]) {
        await writer.db.patch(letter._id, { body, sealed_template, template_key: undefined, content_revision: revision });
      },
    };
  },
};

export const dailySources = {
  daily_question_answers: answers,
  first_day_drafts: drafts,
  letters,
} satisfies Record<string, LegacySource>;
