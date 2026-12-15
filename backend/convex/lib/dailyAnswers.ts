import type { Doc } from "../_generated/dataModel";
import { canAccessCoupleContent, getCurrentEntitledCoupleId, isActiveCoupleMember } from "./access";
import { runClientOperation } from "./clientOperations";
import { getOrCreateCoupleDayAt } from "./coupleDays";
import type { ReaderCtx, WriterCtx } from "./db";
import { getByUuid, withUpdatedAt } from "./db";
import { checkViolation, fail, uniqueViolation } from "./errors";
import { newUuid, uuidArg } from "./ids";
import { deleteFavoritesOfTarget } from "./favoriteRows";
import { jsonbByteLength, jsonbText } from "./json";
import { enqueueDailyPartnerPush } from "./dailyPartnerPush";
import { verifyAnswerProtection, type ProtectedAnswer } from "./dailyAnswerProtection";
import { encryptionRequired, refuseEncryption, requireSealed } from "./encryption";
import { deleteReactionsOf } from "./reactions";
import { tombstoneReportTargets } from "./reports";
import { applyCoupleActivity } from "./streaks";
import { addMs, nowIso } from "./time";
import { touchQuestionThread } from "./threadSummary";
import {
  ensureDailyQuestion,
  instanceDay,
  instancesOfDay,
  isTopicInstance,
  isVisibleAnswer,
  ownAnswerPage,
  visibleAnswersOf,
  type HistoryPage,
  type LoadedDailyQuestion,
} from "./dailyQuestions";
import { isUsableMediaAsset, MEDIA_DESCRIPTION_MAX_LENGTH } from "./mediaAssetState";
import { queueOldMediaAssetIfOrphaned } from "./mediaOrphans";

/**
 * Daily answers: reveal rules, read models, and the answer writes. The reveal rule
 * (`internal.can_view_daily_answer`) used to live in RLS policies, so every read
 * here applies it: an answer is visible to its author, and to the partner only
 * after the partner has a visible answer on the same instance.
 */

export type DailyAnswerDetailRow = {
  couple_day_id: string;
  instance_id: string;
  answer_user_id: string;
  answer_id: string;
  answered_at: string;
  is_own_answer: boolean;
  can_view_answer: boolean;
  text_body: string | null;
  media_accessibility_text: string | null;
  selected_user_id: string | null;
  selected_option: string | null;
  answer_revision?: string;
  answer_topic_id?: string;
  media_asset_ids: string[];
};

/** Remembers `can_access_couple_content` for one viewer during a read. */
export class CoupleAccessCache {
  private cache = new Map<string, boolean>();

  constructor(
    private ctx: ReaderCtx,
    readonly userId: string,
  ) {}

  async canAccess(coupleId: string): Promise<boolean> {
    let allowed = this.cache.get(coupleId);
    if (allowed === undefined) {
      allowed = await canAccessCoupleContent(this.ctx, this.userId, coupleId);
      this.cache.set(coupleId, allowed);
    }
    return allowed;
  }
}

async function viewerHasVisibleAnswer(ctx: ReaderCtx, userId: string, instanceId: string): Promise<boolean> {
  const answer = await ctx.db
    .query("daily_question_answers")
    .withIndex("by_instance_id_user_id", (q) => q.eq("instance_id", instanceId).eq("user_id", userId))
    .unique();
  return isVisibleAnswer(answer);
}

/** Port of `internal.can_view_daily_answer` for an answer row the caller already loaded. */
export async function canViewDailyAnswer(
  ctx: ReaderCtx,
  access: CoupleAccessCache,
  answer: Doc<"daily_question_answers">,
  day: Doc<"couple_days">,
): Promise<boolean> {
  if (!isVisibleAnswer(answer) || !(await access.canAccess(day.couple_id))) {
    return false;
  }
  return answer.user_id === access.userId || (await viewerHasVisibleAnswer(ctx, access.userId, answer.instance_id));
}

async function visibleMediaAssetIds(ctx: ReaderCtx, answerId: string): Promise<string[]> {
  const links = await ctx.db
    .query("daily_answer_media")
    .withIndex("by_answer_id_sort_order", (q) => q.eq("answer_id", answerId))
    .collect();
  if (links.length === 0) return [];
  const assets = await Promise.all(links.map((link) => getByUuid(ctx, "media_assets", link.media_asset_id)));
  const ids: string[] = [];
  for (const asset of assets) {
    if (asset && isUsableMediaAsset(asset)) {
      ids.push(asset.id);
    }
  }
  return ids;
}

export async function detailRow(
  ctx: ReaderCtx,
  userId: string,
  day: Doc<"couple_days">,
  instance: Doc<"daily_question_instances">,
  answer: Doc<"daily_question_answers">,
  canView: boolean,
): Promise<DailyAnswerDetailRow> {
  let textBody: string | null = null;
  let selectedUserId: string | null = null;
  let selectedOption: string | null = null;
  let mediaAssetIds: string[] = [];
  if (canView && answer.answer_revision) {
    textBody = answer.sealed_text ?? null;
    selectedUserId = answer.sealed_partner_choice ?? null;
    selectedOption = answer.sealed_option_choice ?? null;
    mediaAssetIds = await visibleMediaAssetIds(ctx, answer.id);
  } else if (canView) {
    const [text, choice, option, mediaIds] = await Promise.all([
      ctx.db
        .query("daily_answer_text")
        .withIndex("by_answer_id", (q) => q.eq("answer_id", answer.id))
        .unique(),
      ctx.db
        .query("daily_answer_partner_choice")
        .withIndex("by_answer_id", (q) => q.eq("answer_id", answer.id))
        .unique(),
      ctx.db
        .query("daily_answer_option_choice")
        .withIndex("by_answer_id", (q) => q.eq("answer_id", answer.id))
        .unique(),
      visibleMediaAssetIds(ctx, answer.id),
    ]);
    textBody = text?.body ?? null;
    selectedUserId = choice?.selected_user_id ?? null;
    selectedOption = option?.option ?? null;
    mediaAssetIds = mediaIds;
  }
  return {
    couple_day_id: day.id,
    instance_id: instance.id,
    answer_user_id: answer.user_id,
    answer_id: answer.id,
    answered_at: answer.created_at,
    is_own_answer: answer.user_id === userId,
    can_view_answer: canView,
    ...(canView && answer.answer_revision ? {
      answer_revision: answer.answer_revision,
      ...(isTopicInstance(instance) ? { answer_topic_id: instance.question_id } : {}),
    } : {}),
    text_body: textBody,
    media_accessibility_text: canView && mediaAssetIds.length > 0 ? answer.media_accessibility_text ?? null : null,
    selected_user_id: selectedUserId,
    selected_option: selectedOption,
    media_asset_ids: mediaAssetIds,
  };
}

function compareStrings(a: string, b: string): number {
  return a < b ? -1 : a > b ? 1 : 0;
}

/** Port of `internal.get_daily_answer_details`: every visible answer on one couple day, with the reveal rule applied. */
export async function getDailyAnswerDetails(
  ctx: ReaderCtx,
  userId: string,
  coupleDayId: string,
  options?: { trustedAccess?: boolean },
): Promise<DailyAnswerDetailRow[]> {
  const day = await getByUuid(ctx, "couple_days", coupleDayId);
  if (!day) return [];
  if (!options?.trustedAccess) {
    const access = new CoupleAccessCache(ctx, userId);
    if (!(await access.canAccess(day.couple_id))) return [];
  }
  const instances = await ctx.db
    .query("daily_question_instances")
    .withIndex("by_couple_day_id_status", (q) => q.eq("couple_day_id", day.id).eq("status", "active"))
    .collect();
  const groups = await Promise.all(
    instances.map(async (instance) => {
      const answers = await visibleAnswersOf(ctx, instance.id);
      const viewerAnswered = answers.some((answer) => answer.user_id === userId);
      return await Promise.all(
        answers.map((answer) =>
          detailRow(ctx, userId, day, instance, answer, answer.user_id === userId || viewerAnswered),
        ),
      );
    }),
  );
  return groups.flat().sort((a, b) => compareStrings(a.answered_at, b.answered_at));
}

/**
 * Port of `internal.get_daily_answer_details_for_context`. Rows come from the given
 * couple only. Content shows when the answer is the viewer's own or the viewer has
 * answered the same instance.
 */
export async function getDailyAnswerDetailsForContext(
  ctx: ReaderCtx,
  coupleDayIds: string[],
  userId: string,
  coupleId: string,
  loaded: LoadedDailyQuestion[],
): Promise<DailyAnswerDetailRow[]> {
  const wantedDayIds = new Set(coupleDayIds);
  // `loaded` already contains every active instance and its visible answers for every selected day;
  // shuffled instances cannot have answers.
  const matching = loaded.filter((item) => wantedDayIds.has(item.day.id) && item.day.couple_id === coupleId);
  const groups = await Promise.all(
    matching.map(async ({ day, instance, answers }) => {
      const viewerAnswered = answers.some((answer) => answer.user_id === userId);
      return await Promise.all(
        answers.map(async (answer) => ({
          row: await detailRow(ctx, userId, day, instance, answer, answer.user_id === userId || viewerAnswered),
          startsAt: day.starts_at,
        })),
      );
    }),
  );
  return groups
    .flat()
    .sort(
      (a, b) =>
        compareStrings(b.startsAt, a.startsAt) ||
        compareStrings(a.row.answered_at, b.row.answered_at) ||
        compareStrings(a.row.answer_id, b.row.answer_id),
    )
    .map((item) => item.row);
}

/**
 * Port of `internal.get_daily_answer_history_details`: both partners' answers on the instances of one
 * page of the viewer's answers (`ownAnswerPage`). The app asks for pages until `next_before` is null.
 */
export async function getDailyAnswerHistoryDetails(
  ctx: ReaderCtx,
  userId: string,
  coupleId: string,
  before: string | undefined,
): Promise<HistoryPage<DailyAnswerDetailRow>> {
  const access = new CoupleAccessCache(ctx, userId);
  if (!(await access.canAccess(coupleId))) return { rows: [], next_before: null };
  const { answers: ownAnswers, nextBefore } = await ownAnswerPage(ctx, userId, before);
  const groups = await Promise.all(
    ownAnswers.map(async (ownAnswer) => {
      if (!isVisibleAnswer(ownAnswer)) return [];
      const instance = await getByUuid(ctx, "daily_question_instances", ownAnswer.instance_id);
      // Topic answers live only in their topic, so the daily history leaves them out.
      if (!instance || instance.status !== "active" || isTopicInstance(instance)) return [];
      const [day, answers] = await Promise.all([
        getByUuid(ctx, "couple_days", instance.couple_day_id),
        visibleAnswersOf(ctx, instance.id),
      ]);
      if (!day || day.couple_id !== coupleId) return [];
      // `ownAnswer` is visible for `userId` and couple access is already verified above, so all visible
      // answers on this instance are viewable by `userId`.
      return await Promise.all(
        answers.map(async (answer) => ({
          row: await detailRow(ctx, userId, day, instance, answer, true),
          startsAt: day.starts_at,
        })),
      );
    }),
  );
  return {
    rows: groups
      .flat()
      .sort(
        (a, b) =>
          compareStrings(b.startsAt, a.startsAt) ||
          compareStrings(a.row.answered_at, b.row.answered_at),
      )
      .map((item) => item.row),
    next_before: nextBefore,
  };
}

// ---- writes ----

/** `btrim(x)`: removes spaces only, not other whitespace. */
function btrim(value: string): string {
  return value.replace(/^ +| +$/g, "");
}

function charLength(value: string): number {
  return Array.from(value).length;
}

/** `payload ->> key` for a parsed jsonb value: missing and null give '' (after `coalesce`). */
function payloadText(value: unknown): string {
  if (value === null || value === undefined) return "";
  if (typeof value === "string") return value;
  if (typeof value === "object") return jsonbText(value);
  return String(value);
}

async function answerKindsOf(ctx: ReaderCtx, versionId: string): Promise<string[]> {
  const rows = await ctx.db
    .query("question_answer_kinds")
    .withIndex("by_question_version_id_answer_kind", (q) => q.eq("question_version_id", versionId))
    .collect();
  return rows.map((row) => row.answer_kind).sort();
}

type AnswerContext = {
  instance: Doc<"daily_question_instances">;
  day: Doc<"couple_days">;
};

async function instanceContext(
  ctx: ReaderCtx,
  instanceId: string,
  shuffledMessage: string,
): Promise<AnswerContext> {
  const instance = await getByUuid(ctx, "daily_question_instances", instanceId);
  if (!instance) {
    return fail("22023", "daily question instance was not found");
  }
  if (instance.status === "shuffled") {
    return fail("23514", shuffledMessage);
  }
  const day = (await instanceDay(ctx, instance))!;
  return { instance, day };
}

/** Ports of the `assert_daily_answer_text_allowed` and `assert_daily_answer_partner_choice_allowed` triggers, then the insert. */
async function upsertAnswerText(ctx: WriterCtx, answer: Doc<"daily_question_answers">, instance: Doc<"daily_question_instances">, body: string) {
  if (!(await answerKindsOf(ctx, instance.question_version_id)).includes("text")) {
    fail("23514", "text answers are not allowed for this question");
  }
  const existing = await ctx.db
    .query("daily_answer_text")
    .withIndex("by_answer_id", (q) => q.eq("answer_id", answer.id))
    .unique();
  if (existing) {
    await ctx.db.patch(existing._id, { body });
  } else {
    await ctx.db.insert("daily_answer_text", { answer_id: answer.id, couple_id: instance.couple_id, body });
  }
}

async function upsertAnswerPartnerChoice(
  ctx: WriterCtx,
  answer: Doc<"daily_question_answers">,
  instance: Doc<"daily_question_instances">,
  selectedUserId: string,
) {
  if (!(await answerKindsOf(ctx, instance.question_version_id)).includes("partner_choice")) {
    fail("23514", "partner choice answers are not allowed for this question");
  }
  if (!(await isActiveCoupleMember(ctx, selectedUserId, instance.couple_id))) {
    fail("23514", "partner choice must select an active couple member");
  }
  const existing = await ctx.db
    .query("daily_answer_partner_choice")
    .withIndex("by_answer_id", (q) => q.eq("answer_id", answer.id))
    .unique();
  if (existing) {
    await ctx.db.patch(existing._id, { selected_user_id: selectedUserId });
  } else {
    await ctx.db.insert("daily_answer_partner_choice", { answer_id: answer.id, selected_user_id: selectedUserId });
  }
}

/** Port of the `assert_daily_answer_media_allowed` trigger, then the insert. */
async function insertAnswerMedia(
  ctx: WriterCtx,
  answer: Doc<"daily_question_answers">,
  instance: Doc<"daily_question_instances">,
  mediaAssetId: string,
  sortOrder: number,
) {
  const asset = await getByUuid(ctx, "media_assets", mediaAssetId);
  const requiredKind = asset?.media_type === "image" ? "photo" : asset?.media_type === "voice" ? "voice" : null;
  if (
    !asset ||
    requiredKind === null ||
    asset.owner_user_id !== answer.user_id ||
    asset.couple_id !== instance.couple_id ||
    asset.reserved_parent_kind !== "daily_answer_media" ||
    asset.reserved_parent_id !== answer.id ||
    (asset.upload_purpose !== "daily_answer_media" && asset.upload_purpose !== "voice_note") ||
    !isUsableMediaAsset(asset)
  ) {
    fail("23514", "daily answer media asset is not usable for this answer");
  }
  if (!(await answerKindsOf(ctx, instance.question_version_id)).includes(requiredKind)) {
    fail("23514", "media answer kind is not allowed for this question");
  }
  if (sortOrder < 1 || sortOrder > 10) {
    checkViolation("daily_answer_media", "daily_answer_media_sort_order_check");
  }
  const duplicate = await ctx.db
    .query("daily_answer_media")
    .withIndex("by_answer_id_media_asset_id", (q) => q.eq("answer_id", answer.id).eq("media_asset_id", mediaAssetId))
    .first();
  if (duplicate) {
    uniqueViolation("daily_answer_media_primary_key");
  }
  await ctx.db.insert("daily_answer_media", { answer_id: answer.id, media_asset_id: mediaAssetId, sort_order: sortOrder });
}

export type ClientOperationArgs = {
  clientOperationId: string;
  clientId: string;
  clientSequence: number;
  localCreatedAt: string;
};

const MAX_ANSWER_PAYLOAD_BYTES = 65_536;
/** How long after it was written an answer still counts for the streak on its own day. */
const OFFLINE_ANSWER_GRACE_MS = 24 * 3_600_000;

/** The object check and size cap that run before an answer's client operation. */
export function assertAnswerPayloadShape(payload: unknown): Record<string, unknown> {
  if (payload === null || typeof payload !== "object" || Array.isArray(payload)) {
    fail("23514", "answer payload must be an object");
  }
  const answerPayload = payload as Record<string, unknown>;
  const answerContent = { ...answerPayload };
  delete answerContent.media_accessibility_text;
  // Keep the existing answer limit, with room for the longest description on top.
  if (jsonbByteLength(answerContent) > 16_384 || jsonbByteLength(payload) > MAX_ANSWER_PAYLOAD_BYTES) {
    fail("23514", "answer payload is too large");
  }
  return answerPayload;
}

export type ParsedAnswer = {
  protection?: ProtectedAnswer;
  answerId: string;
  textBody: string;
  selectedPartnerUserId: string | null;
  selectedOption: "a" | "b" | null;
  mediaAssetIds: string[];
  mediaAccessibilityText?: string;
};

/**
 * Checks an answer's parts against the instance's answer kinds and couple, and that the user
 * has no answer on the instance yet. Daily and topic answers share it.
 */
export async function parseAnswerPayload(
  ctx: WriterCtx,
  userId: string,
  instance: Doc<"daily_question_instances">,
  body: Record<string, unknown>,
  protection: ProtectedAnswer | undefined,
): Promise<ParsedAnswer> {
  const allowedKinds = await answerKindsOf(ctx, instance.question_version_id);
  const providedKinds: string[] = [];

  const textBody = protection ? "" : btrim(payloadText(body.text));
  if (textBody !== "" || protection?.sealed_text) {
    if (charLength(textBody) > 2000) {
      fail("23514", "answer text is too long");
    }
    providedKinds.push("text");
  }

  const partnerChoiceText = protection ? "" : payloadText(body.partner_choice_user_id);
  const selectedPartnerUserId = partnerChoiceText === "" ? null : uuidArg(partnerChoiceText);
  if (selectedPartnerUserId !== null || protection?.sealed_partner_choice) {
    providedKinds.push("partner_choice");
  }

  const optionText = protection ? "" : payloadText(body.option_choice);
  if (optionText !== "" && optionText !== "a" && optionText !== "b") {
    fail("23514", "option choice must be a or b");
  }
  const selectedOption = optionText === "" ? null : (optionText as "a" | "b");
  if (selectedOption !== null || protection?.sealed_option_choice) {
    providedKinds.push("either_or");
  }

  if ("media_asset_ids" in body && !Array.isArray(body.media_asset_ids)) {
    fail("23514", "media_asset_ids must be an array");
  }
  const mediaAssetIds: string[] = [];
  for (const item of (body.media_asset_ids as unknown[] | undefined) ?? []) {
    const mediaAssetId = item === null ? null : uuidArg(payloadText(item));
    const asset = mediaAssetId === null ? null : await getByUuid(ctx, "media_assets", mediaAssetId);
    const mediaKind = asset?.media_type === "image" ? "photo" : asset?.media_type === "voice" ? "voice" : null;
    if (
      !asset ||
      mediaKind === null ||
      asset.owner_user_id !== userId ||
      asset.couple_id !== instance.couple_id ||
      asset.reserved_parent_kind !== "daily_answer_media" ||
      !isUsableMediaAsset(asset)
    ) {
      fail("23514", "daily answer media asset is not usable");
    }
    mediaAssetIds.push(asset.id);
    if (!providedKinds.includes(mediaKind)) {
      providedKinds.push(mediaKind);
    }
  }

  if (providedKinds.length === 0) {
    fail("23514", "answer payload must include at least one answer kind");
  }
  for (const kind of providedKinds) {
    if (!allowedKinds.includes(kind)) {
      fail("23514", "answer kind is not allowed for this question");
    }
  }
  // A "pick one of two" answer always picks. The why line on its own is not an answer.
  if (allowedKinds.includes("either_or") && !providedKinds.includes("either_or")) {
    fail("23514", "option choice is required");
  }

  const accessibility = body.media_accessibility_text;
  if (accessibility !== undefined && typeof accessibility !== "string") {
    fail("23514", "media accessibility text must be text");
  }
  const mediaAccessibilityText = typeof accessibility === "string" ? (protection ? accessibility : accessibility.trim()) : undefined;
  if (!protection && mediaAccessibilityText && (charLength(mediaAccessibilityText) > MEDIA_DESCRIPTION_MAX_LENGTH || mediaAssetIds.length !== 1)) {
    fail("23514", `media accessibility text requires one attachment and at most ${MEDIA_DESCRIPTION_MAX_LENGTH} characters`);
  }
  const answerIdText = payloadText(body.answer_id);
  const answerId = answerIdText === "" ? newUuid() : uuidArg(answerIdText);
  if (await getByUuid(ctx, "daily_question_answers", answerId)) {
    uniqueViolation("daily_question_answers_pkey");
  }
  const existingOwn = await ctx.db
    .query("daily_question_answers")
    .withIndex("by_instance_id_user_id", (q) => q.eq("instance_id", instance.id).eq("user_id", userId))
    .first();
  if (existingOwn) {
    uniqueViolation("daily_question_answers_instance_user_unique");
  }
  return { answerId, textBody, selectedPartnerUserId, selectedOption, mediaAssetIds, mediaAccessibilityText, protection };
}

/** Port of `internal.submit_daily_answer`. Returns the answer id. */
export async function submitDailyAnswer(
  ctx: WriterCtx,
  userId: string,
  instanceId: string,
  payload: unknown,
  operation: ClientOperationArgs,
): Promise<string> {
  const body = assertAnswerPayloadShape(payload);
  const protection = await verifyAnswerProtection(ctx, userId, body, operation.clientOperationId, { instanceId });

  const result = await runClientOperation(
    ctx,
    userId,
    {
      client_operation_id: operation.clientOperationId,
      client_id: operation.clientId,
      client_sequence: operation.clientSequence,
      local_created_at: operation.localCreatedAt,
      operation_kind: "submit_daily_answer",
      idempotency_scope: "daily_challenges",
      request: { kind: "submit_daily_answer", instance_id: instanceId, payload },
    },
    async () => {
      const { instance, day } = await instanceContext(ctx, instanceId, "shuffled daily questions cannot be answered");
      if (isTopicInstance(instance)) {
        fail("23514", "topic questions are answered with submit_topic_answer");
      }

      // After its day, a question stays open only for the partner who has not answered it yet.
      const partnerAnswered = (await visibleAnswersOf(ctx, instance.id)).some((answer) => answer.user_id !== userId);
      if (operation.localCreatedAt < day.starts_at || (operation.localCreatedAt >= day.ends_at && !partnerAnswered)) {
        fail("23514", "daily answer timestamp is outside the question day");
      }
      if (!(await canAccessCoupleContent(ctx, userId, day.couple_id))) {
        fail("42501", "active entitled couple access is required");
      }
      if (!(await isActiveCoupleMember(ctx, userId, day.couple_id))) {
        fail("42501", "answer user must be an active couple member");
      }

      const parsed = await parseAnswerPayload(ctx, userId, instance, body, protection);
      // assert_daily_question_answer_member: the author is an active member (checked above).
      // An answer counts for the streak on the day it was written when it reaches the server within a
      // day of that, which covers a phone that was offline overnight or on a flight. Later than that
      // it counts today. Without the limit a phone clock set back fills any missed day, and a broken
      // streak comes back without the restore.
      const now = nowIso();
      const writtenRecently = operation.localCreatedAt < now && operation.localCreatedAt >= addMs(now, -OFFLINE_ANSWER_GRACE_MS);
      const answeredAt = writtenRecently ? operation.localCreatedAt : now;
      await insertDailyAnswer(ctx, { userId, instance, ...parsed, notifyPartner: true, answeredAt });
      return { answer_id: parsed.answerId };
    },
  );
  return result.answer_id;
}

/**
 * Writes a checked answer: the answer row and its parts. A daily answer also counts for the
 * streak on the couple day of `answeredAt`, and with `notifyPartner` tells the partner through
 * their daily push lane. The caller has checked access, the answer kinds, and that the user has
 * no answer on the instance yet.
 */
export async function insertDailyAnswer(
  ctx: WriterCtx,
  input: ParsedAnswer & {
    userId: string;
    instance: Doc<"daily_question_instances">;
    notifyPartner: boolean;
    /** When the person answered, for the streak day. Topic answers count their own activity. */
    answeredAt: string;
  },
): Promise<void> {
  const { userId, instance } = input;
  const now = nowIso();
  const answerDocId = await ctx.db.insert("daily_question_answers", {
    ...input.protection,
    id: input.answerId,
    media_accessibility_text: input.mediaAccessibilityText || undefined,
    instance_id: instance.id,
    user_id: userId,
    created_at: now,
    updated_at: now,
    moderation_status: "visible",
  });
  const answer = (await ctx.db.get(answerDocId))!;

  if (input.textBody !== "") {
    await upsertAnswerText(ctx, answer, instance, input.textBody);
  }
  if (input.selectedPartnerUserId !== null) {
    await upsertAnswerPartnerChoice(ctx, answer, instance, input.selectedPartnerUserId);
  }
  if (input.selectedOption !== null) {
    await ctx.db.insert("daily_answer_option_choice", { answer_id: answer.id, option: input.selectedOption });
  }
  for (const [index, mediaAssetId] of input.mediaAssetIds.entries()) {
    await insertAnswerMedia(ctx, answer, instance, mediaAssetId, index + 1);
  }
  await touchQuestionThread(ctx, instance.couple_id, instance.question_id);

  if (isTopicInstance(instance)) return;
  await applyCoupleActivity(ctx, {
    couple_id: instance.couple_id,
    user_id: userId,
    couple_day_id: await getOrCreateCoupleDayAt(ctx, instance.couple_id, input.answeredAt),
    activity_kind: "daily_answer_submitted",
    occurred_at: input.answeredAt,
    dedupe_key: `daily_answer_submitted:${answer.id}`,
    metadata: { source: "daily_question", instance_id: instance.id, question_id: instance.question_id },
  });
  if (input.notifyPartner) {
    await enqueueDailyPartnerPush(ctx, answer, instance);
  }
}

/** Port of `internal.update_daily_answer_text`. */
export async function updateDailyAnswerText(
  ctx: WriterCtx,
  userId: string,
  instanceId: string,
  text: string | null | undefined,
  operation: ClientOperationArgs,
  edit?: { answerId: string; previous: string; proof: string },
): Promise<string> {
  const body = edit ? text ?? "" : btrim(text ?? "");
  if (edit) {
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const expected = { userId, coupleId, audience: "g" as const, object: `${edit.answerId}:${instanceId}` };
    const revision = operation.clientOperationId;
    const [message, proof] = await Promise.all([
      requireSealed(ctx, body, { ...expected, kind: "daily_text", revision, maxBytes: 8_000 }),
      requireSealed(ctx, edit.proof, { ...expected, kind: "first_day_edit", revision: `${revision}:${edit.previous}`, maxBytes: 1 }),
    ]);
    if (!message.size || proof.size !== 1 || proof.device !== message.device) return refuseEncryption();
  } else {
    if (body.trimStart().startsWith("p1.") || await encryptionRequired(ctx, userId)) return refuseEncryption();
    if (body === "") fail("23514", "answer text is required");
    if (charLength(body) > 2000) fail("23514", "answer text is too long");
  }
  const result = await runClientOperation(
    ctx,
    userId,
    {
      client_operation_id: operation.clientOperationId,
      client_id: operation.clientId,
      client_sequence: operation.clientSequence,
      local_created_at: operation.localCreatedAt,
      operation_kind: "update_daily_answer_text",
      idempotency_scope: "daily_challenges",
      request: { kind: "update_daily_answer_text", instance_id: instanceId, text: body, ...(edit ? { edit } : {}) },
    },
    async () => {
      const { instance, day } = await instanceContext(ctx, instanceId, "shuffled daily questions cannot be edited");
      // A topic question has no day to end, so its answer can change until the partner answers.
      if (
        !isTopicInstance(instance) &&
        (operation.localCreatedAt < day.starts_at || operation.localCreatedAt >= day.ends_at)
      ) {
        fail("23514", "daily answer timestamp is outside the question day");
      }
      if (!(await canAccessCoupleContent(ctx, userId, day.couple_id))) {
        fail("42501", "active entitled couple access is required");
      }
      const own = await ctx.db
        .query("daily_question_answers")
        .withIndex("by_instance_id_user_id", (q) => q.eq("instance_id", instance.id).eq("user_id", userId))
        .unique();
      if (!own || own.deleted_at !== undefined) {
        fail("22023", "there is no answer to edit");
      }
      // Once the partner has answered, the answer is revealed and can no longer change.
      const partnerAnswered = (await visibleAnswersOf(ctx, instance.id)).some((answer) => answer.user_id !== userId);
      if (partnerAnswered) {
        fail("23514", "answers cannot be edited after your partner has answered");
      }
      const kinds = await answerKindsOf(ctx, instance.question_version_id);
      if (!kinds.includes("text")) {
        fail("23514", "answer kind is not allowed for this question");
      }
      if (edit) {
        if (kinds.length !== 1 || !isVisibleAnswer(own) || own.id !== edit.answerId || !own.sealed_text) {
          return refuseEncryption();
        }
        if (own.answer_revision !== edit.previous) return fail("23505", "answer revision has changed");
        await ctx.db.patch(own._id, withUpdatedAt({
          sealed_text: body, answer_revision: operation.clientOperationId, created_at: nowIso(),
        }));
        return { answer_id: own.id };
      }
      await upsertAnswerText(ctx, own, instance, body);
      // Restate the answer's effective time so "answered at" follows the edit.
      await ctx.db.patch(own._id, withUpdatedAt({ created_at: nowIso() }));
      return { answer_id: own.id };
    },
  );
  return result.answer_id;
}

/**
 * Deletes one answer for good: its text, picks and media links, its reactions and the couple's
 * favorites of it. A report about it keeps its snapshot and loses its live reference. Returns
 * the media assets the answer showed. A caller that wants their files gone passes them to
 * `queueOldMediaAssetIfOrphaned` after its last write.
 */
export async function deleteAnswer(
  ctx: WriterCtx,
  coupleId: string,
  answer: Doc<"daily_question_answers">,
): Promise<string[]> {
  const media = await ctx.db
    .query("daily_answer_media")
    .withIndex("by_answer_id_sort_order", (q) => q.eq("answer_id", answer.id))
    .collect();
  for (const link of media) await ctx.db.delete(link._id);
  for (const table of ["daily_answer_text", "daily_answer_partner_choice", "daily_answer_option_choice"] as const) {
    for (const row of await ctx.db.query(table).withIndex("by_answer_id", (q) => q.eq("answer_id", answer.id)).collect()) {
      await ctx.db.delete(row._id);
    }
  }
  await deleteReactionsOf(ctx, "daily_answer", answer.id);
  await deleteFavoritesOfTarget(ctx, coupleId, "daily_answer", answer.id);
  await tombstoneReportTargets(ctx, "daily_answer", answer.id);
  await ctx.db.delete(answer._id);
  const instance = await getByUuid(ctx, "daily_question_instances", answer.instance_id);
  if (instance) await touchQuestionThread(ctx, instance.couple_id, instance.question_id);
  return media.map((link) => link.media_asset_id);
}

/** Port of `public.reset_daily_challenge_for_testing`. Returns how many couple days were reset. */
export async function resetDailyChallengeForCouple(ctx: WriterCtx, coupleId: string): Promise<number> {
  const now = nowIso();
  const days = (
    await ctx.db
      .query("couple_days")
      .withIndex("by_couple_id_starts_at", (q) => q.eq("couple_id", coupleId).lte("starts_at", now))
      .collect()
  ).filter((day) => now < day.ends_at);

  const mediaAssetIds: string[] = [];
  for (const day of days) {
    const instances = await ctx.db
      .query("daily_question_instances")
      .withIndex("by_couple_day_id_status", (q) => q.eq("couple_day_id", day.id))
      .collect();

    // 1. The chats of the day's questions. A chat spans every day its question came back on,
    // so this test reset removes all of it.
    for (const instance of instances) {
      const questionId = (await getByUuid(ctx, "question_versions", instance.question_version_id))?.question_id;
      const link = questionId
        ? await ctx.db
            .query("daily_question_threads")
            .withIndex("by_couple_id_question_id", (q) => q.eq("couple_id", coupleId).eq("question_id", questionId))
            .unique()
        : null;
      if (questionId) await deleteFavoritesOfTarget(ctx, coupleId, "daily_question", questionId);
      if (!link) continue;
      const messages = await ctx.db
        .query("thread_messages")
        .withIndex("by_thread_id_created_at_id", (q) => q.eq("thread_id", link.thread_id))
        .collect();
      for (const message of messages) {
        const media = await ctx.db
          .query("thread_message_media")
          .withIndex("by_message_id_sort_order", (q) => q.eq("message_id", message.id))
          .collect();
        for (const item of media) {
          await tombstoneReportTargets(ctx, "thread_message_media", {
            message_id: item.message_id,
            media_asset_id: item.media_asset_id,
          });
          await ctx.db.delete(item._id);
          mediaAssetIds.push(item.media_asset_id);
        }
        await deleteReactionsOf(ctx, "thread_message", message.id);
        await tombstoneReportTargets(ctx, "thread_message", message.id);
        await ctx.db.delete(message._id);
      }
      await ctx.db.delete(link._id);
      const thread = await getByUuid(ctx, "conversation_threads", link.thread_id);
      if (thread) await ctx.db.delete(thread._id);
    }

    // 2. Every answer and its detail rows.
    for (const instance of instances) {
      const answers = await ctx.db
        .query("daily_question_answers")
        .withIndex("by_instance_id_user_id", (q) => q.eq("instance_id", instance.id))
        .collect();
      for (const answer of answers) mediaAssetIds.push(...(await deleteAnswer(ctx, coupleId, answer)));
    }

    // 3. The day's skips.
    for (const shuffle of await ctx.db
      .query("daily_question_shuffles")
      .withIndex("by_couple_id_question_id_exclude_until", (q) => q.eq("couple_id", coupleId))
      .collect()) {
      if (shuffle.couple_day_id === day.id) await ctx.db.delete(shuffle._id);
    }

    // 4. The instances and who has seen their answers. Replacement links point inside the
    // day, so every row goes together.
    for (const instance of instances) {
      for (const state of await ctx.db
        .query("daily_answer_seen_states")
        .withIndex("by_instance_id_user_id", (q) => q.eq("instance_id", instance.id))
        .collect()) {
        await ctx.db.delete(state._id);
      }
      await ctx.db.delete(instance._id);
    }

    // 5. A fresh question.
    await ensureDailyQuestion(ctx, day.id);
  }
  // After the last write, so each file is judged by what still shows it.
  await queueOldMediaAssetIfOrphaned(ctx, ...mediaAssetIds);
  return days.length;
}
