import { sealedHeader } from "./encryption";
import { encryptedMediaType } from "./mediaEncryption";

type Row = Record<string, unknown>;
type Project = (row: Row) => Row;

function record(value: unknown): value is Row {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function rows(value: unknown, project: Project): unknown {
  return Array.isArray(value) ? value.map(row => record(row) ? project(row) : row) : value;
}

/** Keep the feed position and all visibility decisions. Only a signed owner import
 * can make this payload available again. Never manufacture a revision for it. */
function withheld(row: Row, empty: string[], absent: string[] = [], lists: string[] = []): Row {
  const output: Row = { ...row, legacy_withheld: true };
  for (const field of empty) if (field in output) output[field] = null;
  for (const field of absent) delete output[field];
  for (const field of lists) if (field in output) output[field] = [];
  return output;
}

/** A few fields have no separate revision column. A literal legacy string
 * beginning with "p1." is still text. The recipient verifies the signature. */
function headerOf(value: unknown) {
  if (typeof value !== "string" || !value.startsWith("p1.")) return null;
  try {
    return sealedHeader(value);
  } catch {
    return null;
  }
}

function protectedDescription(value: unknown, object: unknown, personal = false) {
  const header = headerOf(value);
  return header?.kind === "media_description" && header.object === object && header.audience === (personal ? "p" : "g");
}

function oldDescription(row: Row) {
  return row.accessibility_text != null && !protectedDescription(row.accessibility_text, row.media_asset_id);
}

/** Neither memory attachment states nor view-once previews carry a file descriptor.
 * Keep their links without projecting original file metadata while import is pending. */
function fileState(row: Row): Row {
  return {
    ...row, mime_type: row.mime_type === encryptedMediaType ? encryptedMediaType : null,
    width: null, height: null, duration_ms: null,
  };
}

function reactions(value: unknown, delta: boolean) {
  if (!Array.isArray(value)) return value;
  return value.flatMap((reaction: unknown) => {
    if (!record(reaction) || reaction.emoji == null || reaction.emoji_revision != null) return [reaction];
    // A delta must evict any previously cached value. A snapshot replaces the entire list.
    return delta ? [{ ...reaction, emoji: null }] : [];
  });
}

function message(row: Row): Row {
  const oldAttachment = Array.isArray(row.media) && row.media.some((part: unknown) =>
    record(part) && (oldDescription(part) || (row.view_once == null && part.encrypted_media == null)));
  if (oldAttachment || (row.body != null && row.body_revision == null)) {
    return withheld(row, ["body"], ["body_revision", "message_auth"], ["media_asset_ids", "media", "media_states", "reactions"]);
  }
  // Legacy view-once files are excluded from import. Preserve the unopened
  // row and opaque attachment ID. Neither this projection nor the regular
  // download route can give an enrolled client the original file.
  if (row.view_once === "unopened" && row.message_auth == null) {
    return {
      ...withheld(row, ["body"], ["body_revision"], ["media_states", "reactions"]),
      media: rows(row.media, fileState),
    };
  }
  return {
    ...row, reactions: reactions(row.reactions, false),
    media: row.view_once == null ? row.media : rows(row.media, fileState),
  };
}

function summary(row: Row): Row {
  if (row.last_message_body == null || row.last_message_body_revision != null) return row;
  return withheld(row, ["last_message_body", "last_message_media_type"], ["last_message_body_revision", "last_message_auth"]);
}

function memory(row: Row): Row {
  const legacy = (row.title != null && row.title_revision == null) || row.place != null ||
    (row.own_note_body != null && row.own_note_body_revision == null) ||
    (row.partner_note_body != null && row.partner_note_body_revision == null) ||
    (Array.isArray(row.memory_media_states) && row.memory_media_states.some((part: unknown) =>
      record(part) && oldDescription(part)));
  if (!legacy) return { ...row, memory_media_states: rows(row.memory_media_states, fileState) };
  return withheld(
    row, ["title", "place", "own_note_body", "partner_note_body", "thread_id", "call"],
    ["title_revision", "title_object", "sealed_place", "place_revision", "own_note_body_revision", "partner_note_body_revision"],
    ["memory_media_ids", "media_asset_ids", "memory_media_states"],
  );
}

function plan(row: Row): Row {
  return row.title != null && row.title_revision == null ? withheld(row, ["title"], ["title_revision"]) : row;
}

function item(row: Row): Row {
  const header = headerOf(row.title);
  return header?.kind === "together_item" && header.audience === "s" && header.object === row.id &&
    header.revision === row.id && header.author === row.added_by_user_id ? row : withheld(row, ["title"]);
}

function visit(row: Row): Row {
  return row.place != null ? withheld(row, ["place"], ["sealed_place", "place_revision"]) : row;
}

function answer(row: Row): Row {
  // A hidden answer remains hidden, including whether it has been imported.
  if (row.can_view_answer !== true) return row;
  if (row.answer_revision != null && (row.media_accessibility_text == null ||
      protectedDescription(row.media_accessibility_text, row.answer_id))) return row;
  return withheld(
    row, ["text_body", "media_accessibility_text", "selected_user_id", "selected_option"],
    ["answer_revision", "answer_topic_id"], ["media_asset_ids"],
  );
}

function answerPage(page: Row): Row {
  return { ...page, answer_details: rows(page.answer_details, answer) };
}

function favorite(row: Row): Row {
  if (row.kind !== "daily_answer" || !record(row.summary) || row.summary.answer_revision != null) return row;
  return { ...row, summary: withheld(
    row.summary, ["answer_text", "selected_user_id", "selected_option", "option_en", "option_nb", "media_kind"],
    ["option_labels", "answer_revision", "answer_topic_id", "instance_id"],
  ) };
}

function moment(row: Row): Row {
  if (row.kind === "question" && record(row.question)) {
    const question = { ...row.question };
    for (const field of ["own_answer", "partner_answer"]) {
      const detail = question[field];
      if (record(detail) && detail.answer_revision == null) {
        question[field] = {
          ...withheld(detail, ["text", "selected_user_id"], ["answer_revision"]), has_photo: false, has_voice: false,
        };
      }
    }
    return { ...row, question };
  }
  if (!record(row.memory) || row.memory.title_revision != null) return row;
  return { ...row, memory: withheld(row.memory, ["title", "photo_media_asset_id"], ["title_revision", "title_object"]) };
}

function letter(row: Row): Row {
  if (row.content_revision != null || (row.body == null && row.template_key == null && row.media_asset_id == null)) return row;
  return withheld(row, ["body", "template_key", "media_asset_id"], ["content_revision"]);
}

function mailPage(page: unknown) {
  return record(page) ? { ...page, letters: rows(page.letters, letter) } : page;
}

/** An inviter's own first-day drawing can be visible on the canvas before
 * the shared grant exists. Saved and Look Back must wait for that grant. */
function protectedDrawing(row: Row, revision: unknown, canvas = false) {
  const bounds = row.bounds;
  if (!record(bounds) || Object.keys(bounds).some(key => key !== "sealed" && key !== "accessibilityText")) return false;
  const header = headerOf(bounds.sealed);
  const id = canvas ? row.payload_media_asset_id : row.media_asset_id;
  const author = row.author_user_id ?? row.active_revision_author_user_id;
  if (!header || header.author !== author || header.object !== id || header.revision !== id) return false;
  const personal = canvas && header.kind === "widget_draft_bounds" && header.audience === "p";
  if (!personal && (header.kind !== "widget_bounds" || header.audience !== "s")) return false;
  return bounds.accessibilityText == null || protectedDescription(bounds.accessibilityText, revision, personal);
}

const drawingMetadata = [
  "canvas_id", "couple_id", "active_revision_id", "active_revision_moderation_status",
  "active_revision_deleted_at", "canvas_created_at", "canvas_updated_at", "sync_updated_at",
  "revision_id", "author_user_id", "parent_revision_id", "moderation_status", "deleted_at", "created_at", "updated_at",
];

function drawing(row: Row): Row {
  if (row.payload_media_asset_id == null || protectedDrawing(row, row.revision_id ?? row.active_revision_id, true)) return row;
  const result: Row = { payload_media_asset_id: null, legacy_withheld: true };
  for (const key of drawingMetadata) if (key in row) result[key] = row[key];
  return result;
}

function availableFavorite(row: unknown) {
  return !record(row) || row.kind !== "widget_drawing" || (record(row.summary) && protectedDrawing(row.summary, row.target_id));
}

function availableMoment(row: unknown) {
  return !record(row) || row.kind !== "drawing" || (record(row.drawing) && protectedDrawing(row.drawing, row.drawing.revision_id));
}

function widgetPhoto(row: unknown) {
  return record(row) && record(row.encrypted_media) && row.encrypted_media.encrypted_descriptor != null ? row : null;
}

/** Run only for a protected reader, after membership, moderation and the
 * feature's reveal checks. Never touch the source, export or owner import. */
export function withholdLegacyContent(path: string, value: unknown): unknown {
  switch (path) {
    case "threads:get_conversation_threads": return rows(value, summary);
    case "memories:get_memories": return rows(value, memory);
    case "daily:get_today_daily_challenge_snapshot":
    case "daily:get_daily_challenge_snapshot":
    case "daily:start_daily_challenge_snapshot":
    case "daily:shuffle_daily_question_snapshot": return rows(value, answerPage);
    case "favorites:get_favorite_summaries": return Array.isArray(value) ? rows(value.filter(availableFavorite), favorite) : value;
    case "recap:get_recap_moments": return Array.isArray(value) ? rows(value.filter(availableMoment), moment) : value;
    case "widget:get_widget_canvas":
    case "widget:get_widget_drawing_revisions": return rows(value, drawing);
  }
  if (!record(value)) return value;
  switch (path) {
    case "memories:get_memory": return memory(value);
    case "threads:get_thread_messages":
    case "gameConversations:get_game_chat_timeline": return { ...value, messages: rows(value.messages, message) };
    case "reactions:get_reactions": return { ...value, reactions: reactions(value.reactions, true) };
    case "dailyQuestionChat:get_daily_question_chat": return { ...answerPage(value), reactions: reactions(value.reactions, false) };
    case "topics:get_topic": return answerPage(value);
    case "daily:get_daily_answer_history_details": return { ...value, rows: rows(value.rows, answer) };
    case "firstDay:start_first_day_draft":
    case "firstDay:get_first_day_draft": {
      const question = value.question;
      if (!record(question) || question.answer_text == null || question.answer_revision != null) return value;
      return { ...value, question: withheld(question, ["answer_text"], ["answer_revision"]) };
    }
    case "lookBack:get_look_back":
      return record(value.item) ? { ...value, item: availableMoment(value.item) ? moment(value.item) : null } : value;
    case "widgetPhotos:get_widget_photos":
      return { ...value, from_me: widgetPhoto(value.from_me), from_partner: widgetPhoto(value.from_partner) };
    case "letters:get_letters": return {
      ...value, waiting: rows(value.waiting, letter), received: mailPage(value.received), sent: mailPage(value.sent),
    };
    case "letters:get_older_letters": return mailPage(value);
    case "letters:send_letter":
    case "letters:edit_letter":
    case "letters:open_letter": return letter(value);
    case "countdowns:get_countdowns": return { ...value, countdowns: rows(value.countdowns, plan) };
    case "visits:get_visits": return { ...value, visits: rows(value.visits, visit), items: rows(value.items, item) };
    case "callPlans:get_call_plans": return { ...value, plans: rows(value.plans, plan) };
    case "visits:save_visit": return visit(value);
    case "visits:save_together_item":
    case "visits:set_together_item_done": return item(value);
    case "countdowns:save_countdown":
    case "callPlans:save_call_plan":
    case "callPlans:skip_call_plan": return plan(value);
    default: return value;
  }
}
