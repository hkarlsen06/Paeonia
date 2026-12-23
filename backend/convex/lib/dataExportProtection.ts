import type { Doc } from "../_generated/dataModel";
import { getByUuid, type ReaderCtx } from "./db";
import type { ExportScope } from "./dataExportScope";
import { refuseEncryption, sealedHeader } from "./encryption";
import { encryptedMediaExtension, encryptedMediaType } from "./mediaEncryption";
import { privatePushPayload, safeDeliveryError } from "./notificationPrivacy";

type Row = Record<string, unknown>;

// Verify the identity and version again when resolving file bytes. Requiring the original device or
// epoch to still be active here would break an author's access to their own eligible history.
export function requireOwnerDescriptor(asset: Doc<"media_assets">, descriptor: string) {
  const header = sealedHeader(descriptor);
  if (!asset.byte_size || !asset.sha256 || asset.mime_type !== encryptedMediaType ||
      !asset.storage_path.endsWith("." + encryptedMediaExtension) || header.author !== asset.owner_user_id ||
      (header.couple && header.couple !== asset.couple_id) || header.kind !== "media_" + asset.upload_purpose ||
      header.object !== [asset.id, asset.reserved_parent_id, asset.media_type].join(":") ||
      header.revision !== [asset.reserved_by_client_operation_id, asset.byte_size, asset.sha256].join(":")) {
    return refuseEncryption();
  }
}

// A page of authored child records can all point to the same canvas or memory. Read each
// parent once, even while a scheduled purge is behind and the child index still has old rows.
export async function ownedRows(ctx: ReaderCtx, table: string, rows: Row[], scope: ExportScope): Promise<Row[]> {
  const related = async (parentTable: "daily_question_instances" | "memories" | "widget_canvases", key: string) => {
    const ids = [...new Set(rows.map((row) => row[key] as string))];
    const eligible = new Set<string>();
    await Promise.all(ids.map(async (id) => {
      const parent = await getByUuid(ctx, parentTable, id);
      if (parent && scope.all.includes(parent.couple_id)) eligible.add(id);
    }));
    return rows.filter((row) => eligible.has(row[key] as string));
  };
  switch (table) {
    case "daily_question_answers":
      return related("daily_question_instances", "instance_id");
    case "memory_notes":
    case "memory_media":
      return related("memories", "memory_id");
    case "widget_drawing_revisions":
      return related("widget_canvases", "canvas_id");
    case "media_assets":
      return rows.filter((row) => row.bucket !== "report-snapshots" &&
        (row.couple_id === undefined || scope.all.includes(row.couple_id as string)));
    case "latest_partner_locations":
    case "member_status":
      return rows.filter((row) => scope.active.includes(row.couple_id as string));
    case "reactions": {
      const kept: Row[] = [];
      for (const row of rows) {
        if (!scope.all.includes(row.couple_id as string)) continue;
        if (row.target_kind === "thread_message") {
          const message = await getByUuid(ctx, "thread_messages", row.target_id as string);
          if (message && (await getByUuid(ctx, "conversation_threads", message.thread_id))?.deleted_at !== undefined) continue;
        }
        kept.push(row);
      }
      return kept;
    }
    case "thread_messages":
    case "widget_photos":
    case "call_plans":
      return rows.filter((row) => scope.all.includes(row.couple_id as string));
    default:
      return rows;
  }
}

/** These fields have no cleartext representation in a protected transport. A row that
 * holds one as plaintext is exported without it, and the gap is reported.
 * The registry's author and game-specific selectors have already run. */
const sealed: Record<string, Record<string, string>> = {
  profiles: { display_name: "profile_name" },
  couple_members: { partner_nickname: "partner_nickname" },
  thread_messages: { sealed_body: "thread_body" },
  reactions: { emoji: "reaction" },
  daily_question_answers: {
    sealed_text: "daily_text", sealed_option_choice: "daily_option",
    sealed_partner_choice: "daily_partner", media_accessibility_text: "media_description",
  },
  first_day_drafts: { "answer.body": "first_day_answer" },
  letters: { body: "letter_body", sealed_template: "letter_template", occasion: "letter_occasion" },
  couple_notes: { text: "note" },
  stories: { caption: "story_caption" },
  countdowns: { title: "countdown_title" },
  memories: { title: "memory_title", sealed_place: "memory_place" },
  memory_notes: { body: "memory_note" },
  call_plans: { title: "call_plan_title" },
  visits: { sealed_place: "visit_place" },
  together_list_items: { title: "together_item" },
  latest_partner_locations: { sealed_fix: "location_fix" },
  member_status: { "sealed_battery.value": "member_battery", "sealed_talk.value": "member_talk" },
  media_assets: { accessibility_text: "media_description" },
  board_games: { stake: "board_stake", "previous.stake": "board_stake" },
  board_game_history: { stake: "board_stake" },
  board_game_marks: { drawing: "board_mark" },
  game_moves: { sealed_word: "draw_guess_word" },
  game_guesses: { sealed_text: "draw_guess_guess" },
  piccante_retired_hides: {
    sealed_choice: "piccante_interrupted", sealed_chili: "piccante_chili", sealed_note: "piccante_note",
  },
  mind_meld_words: { sealed_word: "mind_meld_word" },
  consensio_rounds: { sealed_topic: "consensio_topic", sealed_spot: "consensio_spot", sealed_guess: "consensio_guess" },
  guess_my_spot_rounds: { sealed_spot: "guess_spot", sealed_guess: "guess_spot_guess" },
  story_chain_stories: { opening_id: "story_opening_id", opening_text: "story_opening", title: "story_title" },
  exquisite_corpse_figures: { name: "creature_name" },
  exquisite_corpse_parts: {
    idea_id: "creature_idea_id", idea_text: "creature_idea", drawing_accessibility_text: "media_description",
  },
};

const retired: Record<string, string[]> = {
  profiles: ["talk_status"],
  visits: ["place"],
  memories: ["place"],
  latest_partner_locations: ["latitude", "longitude", "accuracy_m"],
  member_status: ["battery", "weather"],
  game_moves: ["word", "word_id"],
  game_guesses: ["text"],
  mind_meld_words: ["word"],
  piccante_retired_hides: ["tile", "note"],
  consensio_rounds: ["topic_id", "language", "subject", "left_end", "right_end", "spot", "guess"],
  guess_my_spot_rounds: [
    "spot_latitude", "spot_longitude", "place_name", "place_city", "place_country_code", "taken_on",
    "guess_latitude", "guess_longitude",
  ],
};

function record(value: unknown): value is Row {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

/** A guesser's own signed guess is the only release of another author's gated spot in self-service. */
function releasedSpot(row: Row, userId: string, placer: string): boolean {
  if (row.placer_user_id !== placer || row.guesser_user_id !== userId ||
      !row.guessed_at || typeof row.sealed_guess !== "string") return false;
  const guess = sealedHeader(row.sealed_guess);
  return guess.author === userId && guess.kind === "consensio_guess" && guess.audience === "s" &&
    guess.object === row.id && guess.revision === row.guess_revision && guess.couple === row.couple_id;
}

// Only these fields can include another person's envelope. Check the signed object, version
// and role here too. A completed round cannot release a different round's answer.
function partnerField(header: ReturnType<typeof sealedHeader>, row: Row, target: Row, userId: string): boolean {
  const matches = (object: unknown, revision: unknown) => header.object === object && header.revision === revision;
  const author = header.author;
  if (header.kind === "consensio_spot") {
    return header.audience === "g" && matches(row.id, row.content_revision) && releasedSpot(row, userId, author);
  }
  if (header.audience !== "s") return false;
  switch (header.kind) {
    case "countdown_title":
      return matches(row.id, row.title_revision);
    case "memory_title":
      return (!row.title_object || row.title_revision === row.id) &&
        matches(row.title_object ?? row.id, row.title_revision);
    case "visit_place":
    case "memory_place":
      return matches(row.id, row.place_revision);
    case "together_item":
      return author === row.added_by_user_id && matches(row.id, row.id);
    case "call_plan_title":
      return author === row.saved_by_user_id && matches(row.id, row.title_revision);
    case "story_opening_id":
    case "story_opening":
      return author === row.starter_user_id && matches(row.id, row.opening_revision);
    case "story_title":
      return author === row.titled_by_user_id && matches(row.id, row.title_revision);
    case "creature_name":
      return author === row.named_by_user_id && matches(row.id, row.id);
    case "draw_guess_word":
      return author === row.drawer_user_id && row.guesser_user_id === userId &&
        (row.state === "solved" || row.state === "missed") && matches(row.id, row.id);
    case "board_stake":
      return author === target.first_user_id && (target.stake_by_user_id === undefined || target.stake_by_user_id === author) &&
        matches([row.game_id ?? row.id, target.game_number].join(":"), target.stake_revision);
    case "consensio_topic":
      return author === row.placer_user_id && row.guesser_user_id === userId && matches(row.id, row.content_revision);
    case "consensio_guess":
    case "guess_spot_guess":
      return author === row.guesser_user_id && !!row.guessed_at && matches(row.id, row.guess_revision);
    default:
      return false;
  }
}

function eligibleEnvelope(value: unknown, userId: string, kind: string, scope: ExportScope, row: Row, target = row): boolean {
  if (typeof value !== "string" || !value.startsWith("p1.")) return false;
  const header = sealedHeader(value);
  if (header.kind !== kind) return refuseEncryption();
  // Every non-author cell must be explicitly shared by a current member in an active couple.
  if (header.author !== userId) {
    if (!header.couple || header.couple !== row.couple_id || !scope.active.includes(header.couple) ||
        scope.partners[header.couple] !== header.author || !partnerField(header, row, target, userId)) {
      return refuseEncryption();
    }
  }
  if (header.couple && (!scope.all.includes(header.couple) || (row.couple_id && row.couple_id !== header.couple))) {
    return refuseEncryption();
  }
  return true;
}

// After the registry removes the partner's secret and the unused openings, check both signed
// fields of the requester's own hide and withhold any plaintext from the transport.
function piccante(row: Row, userId: string, scope: ExportScope, missing: string[]) {
  const state = row.state;
  if (!record(state) || !Array.isArray(state.chilis) || !Array.isArray(state.sniffs)) return refuseEncryption();
  state.chilis = state.chilis.flatMap((entry) => {
    if (!record(entry) || entry.user_id !== userId) return [];
    const hide = entry.sealed;
    if (hide === undefined) {
      if (entry.tile !== undefined) missing.push("state.chilis.tile");
      if (entry.note !== undefined) missing.push("state.chilis.note");
      return [];
    }
    if (!record(hide) || !eligibleEnvelope(hide.chili, userId, "piccante_chili", scope, row)
        || !eligibleEnvelope(hide.note, userId, "piccante_note", scope, row)) return refuseEncryption();
    const { revision, chili, note } = hide;
    return [{ user_id: userId, sealed: { revision, chili, note } }];
  });
  state.sniffs = state.sniffs.flatMap((entry) => {
    if (!record(entry) || entry.user_id !== userId) return [];
    if (state.sealed === true) return [{ user_id: userId, tile: entry.tile }];
    missing.push("state.sniffs");
    return [];
  });
}

// A notification row can include a partner name, emoji or delivery-provider error. Reuse
// the serializer for protected pushes.
function protectNotification(row: Row) {
  if (row.last_error !== undefined) row.last_error = safeDeliveryError(row.last_error);
  delete row.dedupe_key;
  delete row.apns_collapse_id;
  if (row.kind !== "breach_notice") {
    delete row.title;
    delete row.body;
  }
  if (row.payload !== undefined) {
    const payload = record(row.payload) && typeof row.kind === "string" ? privatePushPayload(row.kind, row.payload) : null;
    if (payload) row.payload = payload;
    else delete row.payload;
  }
}

function protectMediaMetadata(row: Row, missing: string[]) {
  delete row.storage_path;
  delete row.last_storage_delete_error;
  if (row.encrypted_descriptor || row.upload_purpose === "problem_report_screenshot") return;
  // A plain SHA hashes the original file. Never carry it into a protected transport.
  for (const key of ["sha256", "mime_type", "width", "height", "duration_ms"]) delete row[key];
  if (!row.deleted_at && row.upload_status === "finalized" && row.storage_delete_status === "none" &&
      row.moderation_status !== "removed" && row.moderation_status !== "rejected") {
    missing.push("file_metadata");
  }
}

export function protectExportRow(table: string, row: Row, userId: string, scope: ExportScope): Row {
  const missing: string[] = [];
  if (table === "notification_outbox" || table === "live_activity_push_outbox") protectNotification(row);
  if (table === "media_assets") protectMediaMetadata(row, missing);
  if (table === "profiles") {
    if (row.sealed_display_name !== undefined) row.display_name = row.sealed_display_name;
    delete row.sealed_display_name;
    delete row.shared_display_name;
  }
  // Keep the deletion record while a scheduled purge is pending. Never recover text or keys
  // from stale columns on a tombstone, even if an earlier build left them in the database.
  if (row.deleted_at) {
    for (const path of Object.keys(sealed[table] ?? {})) delete row[path.split(".")[0]!];
    for (const name of retired[table] ?? []) delete row[name];
    if (table === "widget_drawing_revisions") delete row.bounds;
    return row;
  }
  if (table === "piccante_games" || table === "piccante_results") piccante(row, userId, scope, missing);
  if (table === "board_game_history" && typeof row.stake === "string" && row.stake.startsWith("p1.") && !row.game_id) {
    return refuseEncryption();
  }
  if (table === "couple_members" && !scope.all.includes(row.couple_id as string)) {
    delete row.partner_nickname;
    delete row.nickname_revision;
  }
  if (table === "call_plans" && row.saved_by_user_id !== userId && !scope.active.includes(row.couple_id as string)) {
    delete row.title;
    delete row.title_revision;
  }
  if (table === "first_day_drafts") {
    for (const key of Object.keys(row)) if (key.startsWith("gift_")) delete row[key];
  }
  for (const name of retired[table] ?? []) {
    if (row[name] === undefined) continue;
    delete row[name];
    missing.push(name);
  }
  for (const [path, kind] of Object.entries(sealed[table] ?? {})) {
    const [field, inner] = path.split(".");
    const target = inner ? row[field!] : row;
    if (!record(target)) continue;
    const name = inner ?? field!;
    if (target[name] === undefined || eligibleEnvelope(target[name], userId, kind, scope, row, target)) continue;
    delete target[name];
    missing.push(path);
  }
  // Apps before 1.0.2 stop the whole download at a sealed value they don't know, so this one travels
  // without the prefix that marks it as sealed. A newer app puts the prefix back and reads it.
  if (table === "letters" && typeof row.occasion === "string") {
    row.locked_occasion = row.occasion.slice("p1.".length);
    delete row.occasion;
  }
  if (table === "story_chain_stories" && Array.isArray(row.lines)) {
    for (const line of row.lines) {
      if (!record(line)) return refuseEncryption();
      const fields = { text: "story_line", dare_word: "story_dare", dare_word_id: "story_dare_id" };
      for (const [name, kind] of Object.entries(fields)) {
        if (line[name] === undefined) continue;
        if (line.author_user_id !== userId) return refuseEncryption();
        if (!eligibleEnvelope(line[name], userId, kind, scope, row)) {
          delete line[name];
          missing.push("lines." + name);
        }
      }
    }
  }
  const drawing = table === "widget_drawing_revisions" ? row : table === "first_day_drafts" && record(row.drawing) ? row.drawing : null;
  if (drawing) {
    delete drawing.stroke_count;
    delete drawing.point_count;
    delete drawing.sha256;
  }
  if (drawing?.bounds !== undefined) {
    const bounds = drawing.bounds;
    // Materialization can precede the owner's grant. Only the author receives either form.
    const personal = table === "first_day_drafts" || (record(bounds) && typeof bounds.sealed === "string"
      && bounds.sealed.startsWith("p1.") && sealedHeader(bounds.sealed).audience === "p");
    const kind = personal ? "widget_draft_bounds" : "widget_bounds";
    if (record(bounds) && eligibleEnvelope(bounds.sealed, userId, kind, scope, row)) {
      drawing.bounds = { sealed: bounds.sealed };
      if (bounds.accessibilityText !== undefined) {
        if (eligibleEnvelope(bounds.accessibilityText, userId, "media_description", scope, row)) {
          drawing.bounds = { ...drawing.bounds as Row, accessibilityText: bounds.accessibilityText };
        } else {
          missing.push("accessibilityText");
        }
      }
    } else {
      delete drawing.bounds;
      missing.push("bounds");
    }
  }
  if (missing.length > 0) row.unavailable_fields = missing;
  return row;
}
