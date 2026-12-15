import type { Doc } from "../_generated/dataModel";
import { canAccessCoupleContent, findCurrentCouple, listActiveMembers, userHasDirectEntitlement } from "./access";
import { assertNoPendingAccountDeletion } from "./accountDeletion";
import { findCoupleDayAt, getOrCreateCoupleDayAt, resolveCoupleDayAnchorAt } from "./coupleDays";
import { insertDailyAnswer } from "./dailyAnswers";
import {
  QuestionContentReader,
  activeInstanceOfDay,
  activeSystemCollection,
  insertDailyQuestionInstance,
  pickQuestionVersion,
  usableVersionId,
} from "./dailyQuestions";
import type { ReaderCtx, WriterCtx } from "./db";
import { getByUuid, withUpdatedAt } from "./db";
import { currentEncryptionEpoch, encryptionAccount, encryptionRequired, refuseEncryption, sealedHeader } from "./encryption";
import { fail } from "./errors";
import { newUuid } from "./ids";
import { isJsonObject } from "./json";
import { queueOrphanedMediaAssetForDelete } from "./mediaOrphans";
import { nowIso } from "./time";
import {
  getOrCreateWidgetCanvas,
  insertWidgetDrawingRevision,
  isUsableWidgetPayloadAsset,
  payloadIsVisible,
  type WidgetDrawingPayload,
} from "./widgetDrawings";

/**
 * First day drafts: what a person makes before they have a partner. A couple only exists once
 * the partner accepts the invite, so the start date, the answer to the couple's first question,
 * and the first widget drawing wait in `first_day_drafts`. The inviter makes them while they
 * wait. An invited partner who took the inviter's path by mistake makes them too. When the
 * invite is accepted, `materializeFirstDayDrafts` reserves their question and pins each sealed
 * answer to the pair. The joiner's drawing goes on top and reaches the inviter as a gift. A drawing
 * needs a subscription to reach a draft, so a joiner's drawing usually still waits on their
 * phone at pairing, and the app's widget sync sends it to the couple's canvas instead.
 */

type Draft = Doc<"first_day_drafts">;
type DraftDrawing = NonNullable<Draft["drawing"]>;

// Writes and imports verify signatures. A stored personal field can outlive
// the signing installation, but it must still belong to this owner and object.
function personalField(value: unknown, owner: string, kind: string, object: string, revision?: string) {
  if (typeof value !== "string" || !value.startsWith("p1.") || value.length > 12_000) return null;
  try {
    const header = sealedHeader(value);
    return header.audience === "p" && header.author === owner && header.kind === kind &&
      header.object === object && (!revision || header.revision === revision) ? header : null;
  } catch {
    return null;
  }
}

export function hasProtectedFirstDayAnswer(draft: Draft) {
  return !!draft.answer_revision && !!draft.question_version_id &&
    !!personalField(draft.answer?.body, draft.user_id, "first_day_answer", draft.question_version_id, draft.answer_revision);
}

function personalDrawingDescriptor(asset: Doc<"media_assets">) {
  return personalField(asset.encrypted_descriptor, asset.owner_user_id,
    "media_widget_drawing_payload", `${asset.id}:${asset.reserved_parent_id}:drawing_payload`,
    `${asset.reserved_by_client_operation_id}:${asset.byte_size}:${asset.sha256}`);
}

export async function hasProtectedFirstDayDrawing(ctx: ReaderCtx, draft: Draft) {
  const drawing = draft.drawing;
  if (!drawing || drawing.stroke_count !== undefined || drawing.point_count !== undefined ||
      !isJsonObject(drawing.bounds)) return false;
  const { bounds, media_asset_id: id, revision_id: revision } = drawing;
  if (!personalField(bounds.sealed, draft.user_id, "widget_draft_bounds", id, id) ||
      Object.keys(bounds).some(key => key !== "sealed" && key !== "accessibilityText") ||
      (bounds.accessibilityText !== undefined &&
        !personalField(bounds.accessibilityText, draft.user_id, "media_description", revision))) return false;
  const asset = await getByUuid(ctx, "media_assets", id);
  return !!asset && asset.owner_user_id === draft.user_id && asset.couple_id === undefined &&
    asset.reserved_parent_id === revision && !!personalDrawingDescriptor(asset);
}

/** Where a first day drawing upload is stored. The couple's canvas does not exist yet. */
export function firstDayDrawingPath(userId: string, revisionId: string, extension: string): string {
  return `drafts/${userId}/revisions/${revisionId}/drawing.${extension}`;
}

/**
 * A draft write needs a user without an active couple and without a pending account deletion.
 * `entitled` also asks for the user's own subscription or grant.
 */
export async function assertFirstDayDraftAllowed(ctx: ReaderCtx, userId: string, options: { entitled: boolean }): Promise<void> {
  await assertNoPendingAccountDeletion(ctx, userId);
  if (await findCurrentCouple(ctx, userId)) {
    fail("23505", "user already has an active couple");
  }
  if (options.entitled && !(await userHasDirectEntitlement(ctx, userId))) {
    fail("42501", "direct entitlement is required for first day content");
  }
}

/**
 * The question of the couple's current day that the first day question became when the partner
 * joined, found by its question version. Null without a couple or without that question today.
 */
export async function findPairedFirstDayQuestion(
  ctx: ReaderCtx,
  userId: string,
  questionVersionId: string,
): Promise<Doc<"daily_question_instances"> | null> {
  const couple = await findCurrentCouple(ctx, userId);
  const day = couple ? await findCoupleDayAt(ctx, couple.id, nowIso()) : null;
  if (!day) return null;
  const instances = await ctx.db
    .query("daily_question_instances")
    .withIndex("by_couple_day_id_question_version_id", (q) =>
      q.eq("couple_day_id", day.id).eq("question_version_id", questionVersionId),
    )
    .collect();
  return instances.find((instance) => instance.status === "active") ?? null;
}

export async function findFirstDayDraft(ctx: ReaderCtx, userId: string): Promise<Draft | null> {
  return await ctx.db
    .query("first_day_drafts")
    .withIndex("by_user_id", (q) => q.eq("user_id", userId))
    .unique();
}

/** A kind of first day content that waits for the partner. */
export type FirstDayGift = "drawing" | "answer";

/** Which of the user's first day drawing and answer wait in their draft, never what they hold. */
export async function findFirstDayGifts(ctx: ReaderCtx, userId: string): Promise<FirstDayGift[]> {
  const draft = await findFirstDayDraft(ctx, userId);
  if (draft?.gift_couple_id) return [];
  const gifts: FirstDayGift[] = [];
  if (draft?.drawing) gifts.push("drawing");
  if (draft?.answer) gifts.push("answer");
  return gifts;
}

/** A pending gift reserves its question while the inviter is offline. */
export async function hasPendingFirstDayAnswer(ctx: ReaderCtx, coupleId: string, instanceId: string) {
  const members = await listActiveMembers(ctx, coupleId);
  const drafts = await Promise.all(members.map((member) => findFirstDayDraft(ctx, member.user_id)));
  return drafts.some((draft) => draft?.gift_couple_id === coupleId && draft.gift_instance_id === instanceId);
}

/** Gifts can predate the first accepted epoch. A rotation keeps the signing archive
 * available only if every intervening replacement retained its predecessor's keys. */
async function personalArchiveState(ctx: ReaderCtx, owner: string, archive: string, active?: string) {
  if (archive === active) return "retained";
  const current = await encryptionAccount(ctx, owner);
  if (!current || (active && current.archive_id !== active)) return "unknown";
  if (current.archive_id === archive) return "retained";
  const source = await ctx.db.query("encryption_accounts")
    .withIndex("by_archive_id", q => q.eq("archive_id", archive)).unique();
  if (!source?.superseded_at || source.user_id !== owner || source.generation >= current.generation) return "unknown";
  const loss = await ctx.db.query("encryption_accounts")
    .withIndex("by_user_current", q => q.eq("user_id", owner))
    .filter(q => q.and(
      q.gt(q.field("generation"), source.generation), q.lte(q.field("generation"), current.generation),
      q.or(q.eq(q.field("installation.kind"), "abandon"), q.eq(q.field("installation.kind"), "released")),
    )).first();
  return loss ? "lost" : "retained";
}

export async function firstDayDrawingArchiveState(ctx: ReaderCtx, asset: Doc<"media_assets">, active?: string) {
  const descriptor = personalDrawingDescriptor(asset);
  if (!descriptor) return "unknown";
  return personalArchiveState(ctx, asset.owner_user_id, descriptor.archive, active);
}

async function resumeFirstDayDrawing(ctx: WriterCtx, coupleId: string, archives: Map<string, string>, now: string) {
  const canvas = await ctx.db.query("widget_canvases").withIndex("by_couple_id", q => q.eq("couple_id", coupleId)).unique();
  if (!canvas?.active_revision_id || canvas.deleted_at) return;
  const candidate = async (id?: string) => {
    const revision = await getByUuid(ctx, "widget_drawing_revisions", id);
    if (!revision || revision.canvas_id !== canvas.id) return null;
    const owner = revision.author_user_id;
    const active = archives.get(owner);
    const asset = await getByUuid(ctx, "media_assets", revision.payload_media_asset_id);
    if (!active || !asset?.encrypted_descriptor || asset.couple_id !== coupleId || asset.owner_user_id !== owner ||
        asset.reserved_parent_id !== revision.id || asset.upload_purpose !== "widget_drawing_payload" ||
        !payloadIsVisible(revision, asset, owner)) return null;
    if (asset.shared_encrypted_descriptor || !asset.storage_path.startsWith("drafts/")) return { revision, lost: false };
    if (asset.storage_path !== firstDayDrawingPath(owner, revision.id, "bin")) return null;
    const state = await firstDayDrawingArchiveState(ctx, asset, active);
    return state === "unknown" ? null : { revision, lost: state === "lost" };
  };
  let drawing = await candidate(canvas.active_revision_id);
  if (!drawing?.lost) return;
  // Pairing can place one gift per member above a restored canvas. Keep the original
  // revisions and owner envelopes in history, even when neither gift can be released.
  for (let i = 0; i < archives.size && drawing?.lost; i++) {
    drawing = await candidate(drawing.revision.parent_revision_id);
  }
  await ctx.db.patch(canvas._id, { active_revision_id: drawing?.lost ? undefined : drawing?.revision.id, updated_at: now });
}

export async function resumeFirstDay(
  ctx: WriterCtx, coupleId: string, _lost: Set<string>, now: string,
): Promise<void> {
  const [members, epoch] = await Promise.all([listActiveMembers(ctx, coupleId), currentEncryptionEpoch(ctx, coupleId)]);
  if (!epoch?.accepted_by || members.length !== 2) return;
  const archives = new Map(members.map(({ user_id: owner }) =>
    [owner, epoch.creator_id === owner ? epoch.creator_archive_id : epoch.partner_archive_id]));
  await resumeFirstDayDrawing(ctx, coupleId, archives, now);
  for (const [owner, active] of archives) {
    const draft = await findFirstDayDraft(ctx, owner);
    if (!draft?.answer || !draft.gift_instance_id || draft.gift_couple_id !== coupleId ||
        !members.some(m => m.user_id !== owner && m.user_id === draft.gift_partner_id) ||
        !hasProtectedFirstDayAnswer(draft)) continue;
    const archive = sealedHeader(draft.answer.body).archive;
    if (await personalArchiveState(ctx, owner, archive, active) !== "lost") continue;
    // Retain the personal envelope and its original couple. It cannot block a new answer,
    // be granted after a later recovery, or become a draft for some other relationship.
    await ctx.db.patch(draft._id, { gift_instance_id: undefined, gift_answer_id: undefined, updated_at: now });
  }
}

/** A detached answer belongs to its owner's private history. The paired editor must
 * neither reuse its answer ID nor delete that envelope when an explicit save succeeds. */
export async function pairedSaveDraft(ctx: ReaderCtx, userId: string, coupleId: string) {
  const draft = await findFirstDayDraft(ctx, userId);
  if (draft?.gift_couple_id === coupleId && draft.gift_partner_id && !draft.gift_instance_id &&
      !draft.gift_answer_id && hasProtectedFirstDayAnswer(draft)) return null;
  return draft;
}

/** Only the owner gets the personal envelope. The original pair and instance are fixed at acceptance. */
export async function pendingFirstDayAnswer(ctx: ReaderCtx, userId: string) {
  const draft = await findFirstDayDraft(ctx, userId);
  if (!draft?.answer || !draft.answer_revision || !draft.question_version_id || !hasProtectedFirstDayAnswer(draft) ||
      !draft.gift_couple_id || !draft.gift_partner_id || !draft.gift_instance_id || !draft.gift_answer_id) return null;
  const [couple, members, epoch, instance] = await Promise.all([
    findCurrentCouple(ctx, userId), listActiveMembers(ctx, draft.gift_couple_id),
    currentEncryptionEpoch(ctx, draft.gift_couple_id), getByUuid(ctx, "daily_question_instances", draft.gift_instance_id),
  ]);
  if (!epoch?.accepted_by || couple?.id !== draft.gift_couple_id || members.length !== 2 ||
      !members.some((member) => member.user_id !== userId && member.user_id === draft.gift_partner_id) ||
      !instance || instance.status !== "active" || instance.couple_id !== couple.id || !instance.couple_day_id ||
      instance.question_version_id !== draft.question_version_id || !(await canAccessCoupleContent(ctx, userId, couple.id))) {
    return null;
  }
  return {
    draft, instance, gift: {
      couple_id: couple.id, partner_user_id: draft.gift_partner_id, instance_id: instance.id,
      answer_id: draft.gift_answer_id, question_version_id: draft.question_version_id,
      answer_revision: draft.answer_revision, answer_text: draft.answer.body,
    },
  };
}

export async function ensureFirstDayDraft(ctx: WriterCtx, userId: string): Promise<Draft> {
  const existing = await findFirstDayDraft(ctx, userId);
  if (existing) return existing;
  const now = nowIso();
  const docId = await ctx.db.insert("first_day_drafts", {
    user_id: userId,
    created_at: now,
    updated_at: now,
  });
  return (await ctx.db.get(docId))!;
}

/** The first day page has only a text field, so its question must not invite a photo, voice note or pick. */
function firstDayAnswerKinds(kinds: string[]): boolean {
  return kinds.length === 1 && kinds[0] === "text";
}

/**
 * Every new couple starts with this system question, so two people who both started a couple
 * before pairing answered the same one and can see each other's answers on day one.
 * `scripts/check-repo-rules.mjs` keeps it naming a text-only active question.
 */
export const FIRST_DAY_QUESTION_KEY = "memory_first_thing_noticed";

/**
 * The version of the first day question `FIRST_DAY_QUESTION_KEY` names. A backend whose
 * catalog was never synced has no such question, and then the first question is a random one
 * by the daily selection rules. A new couple has no history yet.
 */
export async function pickFirstDayQuestionVersion(ctx: ReaderCtx): Promise<string> {
  const collection = await activeSystemCollection(ctx);
  const pinned = collection
    ? await ctx.db
        .query("questions")
        .withIndex("by_collection_id_key", (q) => q.eq("collection_id", collection.id).eq("key", FIRST_DAY_QUESTION_KEY))
        .unique()
    : null;
  const pinnedVersionId = pinned?.status === "active" ? await usableVersionId(ctx, pinned.id, firstDayAnswerKinds) : null;
  if (pinnedVersionId) return pinnedVersionId;
  return await pickQuestionVersion(ctx, {
    coupleId: null,
    excludedQuestionIds: new Set(),
    history: new Map(),
    acceptsKinds: firstDayAnswerKinds,
  });
}

/** The `get_first_day_draft` result. */
export async function firstDayDraftJson(ctx: ReaderCtx, draft: Draft, drawingOnly = false) {
  const content = !drawingOnly && draft.question_version_id
    ? await new QuestionContentReader(ctx).get(draft.question_version_id) : null;
  const gated = (draft.answer || draft.drawing) && await encryptionRequired(ctx, draft.user_id);
  const answer = !gated || hasProtectedFirstDayAnswer(draft) ? draft.answer : undefined;
  const drawing = !gated || await hasProtectedFirstDayDrawing(ctx, draft) ? draft.drawing : undefined;
  return {
    started_on: drawingOnly ? null : draft.started_on ?? null,
    question: content
      ? {
          question_version_id: content.version.id,
          question_key: content.question.key,
          prompt_en: content.en.prompt,
          prompt_nb: content.nb.prompt,
          short_prompt_en: content.en.short_prompt,
          short_prompt_nb: content.nb.short_prompt,
          answer_text: answer?.body ?? null,
          ...(answer && draft.answer_revision ? { answer_revision: draft.answer_revision } : {}),
          answered_at: answer?.answered_at ?? null,
        }
      : null,
    drawing: drawing
      ? {
          media_asset_id: drawing.media_asset_id,
          revision_id: drawing.revision_id,
          saved_at: drawing.saved_at,
          bounds: drawing.bounds ?? null,
        }
      : null,
    updated_at: draft.updated_at,
  };
}

/** Deletes a user's draft and queues its drawing for deletion. Account deletion calls it. */
export async function deleteFirstDayDraft(ctx: WriterCtx, userId: string): Promise<void> {
  const draft = await findFirstDayDraft(ctx, userId);
  if (!draft) return;
  await ctx.db.delete(draft._id);
  await queueOrphanedMediaAssetForDelete(ctx, draft.drawing?.media_asset_id);
}

function drawingPayload(drawing: DraftDrawing): WidgetDrawingPayload {
  return {
    payloadBytes: drawing.payload_bytes,
    uncompressedBytes: drawing.uncompressed_bytes,
    compression: drawing.compression,
    strokeCount: drawing.stroke_count,
    pointCount: drawing.point_count,
    bounds: drawing.bounds,
    sha256: drawing.sha256,
    validatedAt: drawing.client_decode_validated_at,
    rendererVersion: drawing.client_renderer_version,
    validationVersion: drawing.client_validation_version,
  };
}

/**
 * True when the draft's drawing became the couple's active revision. With `alert`, the other
 * member gets the visible drawing push. Without it they see the drawing in the app.
 */
async function materializeDrawing(
  ctx: WriterCtx,
  coupleId: string,
  draft: Draft,
  drawing: DraftDrawing,
  alert: boolean,
): Promise<boolean> {
  const asset = await getByUuid(ctx, "media_assets", drawing.media_asset_id);
  const payload = drawingPayload(drawing);
  if (
    !asset ||
    asset.reserved_parent_id !== drawing.revision_id ||
    !isUsableWidgetPayloadAsset(asset, {
      ownerUserId: draft.user_id,
      coupleId: undefined,
      storagePath: firstDayDrawingPath(draft.user_id, drawing.revision_id, asset.encrypted_descriptor ? "bin" : "pkdrawing"),
      payload,
    }) ||
    (await getByUuid(ctx, "widget_drawing_revisions", drawing.revision_id))
  ) {
    return false;
  }
  // The asset keeps its drafts path. Media reads check the couple and the revision, not the path.
  await ctx.db.patch(asset._id, withUpdatedAt({ couple_id: coupleId }));
  const canvas = await getOrCreateWidgetCanvas(ctx, coupleId);
  await insertWidgetDrawingRevision(ctx, canvas, {
    id: drawing.revision_id,
    authorUserId: draft.user_id,
    parentRevisionId: canvas.active_revision_id,
    payloadMediaAssetId: asset.id,
    payload,
    alert,
    pendingGrant: !!asset.encrypted_descriptor,
  });
  return true;
}

/**
 * The first couple day at or after `from` that has no question yet. A couple that came back may
 * have today's question already. Its days may follow a zone the members have left, and the end of
 * such a day can fall on the same local date in the members' zone now, where `getOrCreateCoupleDayAt`
 * would make the rest of that date a short day. So each step moves to the later of the day's end and
 * the end of the local day the anchor sees, and a question lands on a whole local day.
 */
async function firstFreeCoupleDay(ctx: WriterCtx, coupleId: string, from: string): Promise<Doc<"couple_days">> {
  let at = from;
  for (;;) {
    const day = (await getByUuid(ctx, "couple_days", await getOrCreateCoupleDayAt(ctx, coupleId, at)))!;
    if (!(await activeInstanceOfDay(ctx, day.id))) return day;
    const anchorEnd = (await resolveCoupleDayAnchorAt(ctx, coupleId, at)).ends_at;
    at = day.ends_at > anchorEnd ? day.ends_at : anchorEnd;
  }
}

/**
 * Reserves the first questions and materializes drawings. Encrypted answers stay personal
 * until the owner grants the saved revision to this verified pair. Runs inside
 * `accept_pairing_invite` after the couple and its members exist. The joining partner is in
 * the app and sees the inviter's content there, so the inviter's drawing sends no visible push.
 * The joiner's drawing goes on top as the active revision and sends the inviter the visible
 * drawing push, because the inviter is not in the app. Streak activity counts for both.
 */
export async function materializeFirstDayDrafts(
  ctx: WriterCtx,
  input: { coupleId: string; creatorUserId: string; partnerUserId: string },
): Promise<void> {
  const unclaimed = async (userId: string) => {
    const draft = await findFirstDayDraft(ctx, userId);
    return draft?.gift_couple_id ? null : draft;
  };
  const creatorDraft = await unclaimed(input.creatorUserId);
  const partnerDraft = await unclaimed(input.partnerUserId);
  // The creator's draft goes first, so the joiner's drawing ends up as the active revision.
  const drafts = [creatorDraft, partnerDraft].filter((draft): draft is Draft => draft !== null);
  if (drafts.length === 0) return;
  // Guard both owners before resolving the pinned question or moving a file.
  // An error rolls back invite acceptance, leaving the original draft for import.
  const gated = await encryptionRequired(ctx, input.creatorUserId) || await encryptionRequired(ctx, input.partnerUserId);
  if (gated) {
    for (const draft of drafts) {
      if (draft.answer && !hasProtectedFirstDayAnswer(draft)) return refuseEncryption();
      if (draft.drawing && !(await hasProtectedFirstDayDrawing(ctx, draft))) return refuseEncryption();
    }
  }
  const now = nowIso();

  const couple = await getByUuid(ctx, "couples", input.coupleId);
  const startedOn = creatorDraft?.started_on ?? partnerDraft?.started_on;
  if (couple && couple.started_on === undefined && startedOn !== undefined) {
    await ctx.db.patch(couple._id, withUpdatedAt({ started_on: startedOn }));
  }

  // A couple day has one question. Drafts normally hold the same pinned question, so both
  // answers land on one instance and can be revealed together. When the drafts hold different
  // questions (a backend without the pinned one), the creator's answered question becomes
  // today's and the partner's becomes the next day's with their answer on it, so no saved
  // answer is lost.
  const reader = new QuestionContentReader(ctx);
  const usable: (Draft & { question_version_id: string })[] = [];
  for (const draft of [creatorDraft, partnerDraft]) {
    if (draft?.question_version_id && (await reader.get(draft.question_version_id))) {
      usable.push({ ...draft, question_version_id: draft.question_version_id });
    }
  }
  const answered = usable.filter((draft) => draft.answer !== undefined);
  const versionIds: string[] = [];
  for (const draft of [...answered, ...usable]) {
    if (!versionIds.includes(draft.question_version_id)) versionIds.push(draft.question_version_id);
  }
  // A question after the first only gets a day when it holds an answer.
  const daysOfQuestions = versionIds.filter(
    (versionId, index) => index === 0 || answered.some((draft) => draft.question_version_id === versionId),
  );
  const pending = new Map<string, string>();
  let dayStart = now;
  for (const versionId of daysOfQuestions) {
    const day = await firstFreeCoupleDay(ctx, input.coupleId, dayStart);
    dayStart = day.ends_at;
    const instanceId = await insertDailyQuestionInstance(ctx, { couple_day_id: day.id, question_version_id: versionId });
    const instance = (await getByUuid(ctx, "daily_question_instances", instanceId))!;
    for (const draft of usable) {
      if (draft.question_version_id !== versionId || !draft.answer) continue;
      if (!(await reader.get(versionId))?.answer_kinds.includes("text")) continue;
      if (draft.answer_revision) {
        pending.set(draft.user_id, instance.id);
        continue;
      }
      if (draft.answer.body.trimStart().startsWith("p1.") || gated) {
        return refuseEncryption();
      }
      await insertDailyAnswer(ctx, {
        userId: draft.user_id,
        instance,
        answerId: newUuid(),
        textBody: draft.answer.body,
        selectedPartnerUserId: null,
        selectedOption: null,
        mediaAssetIds: [],
        notifyPartner: false,
        answeredAt: now,
      });
    }
  }

  for (const draft of drafts) {
    const used = draft.drawing
      ? await materializeDrawing(ctx, input.coupleId, draft, draft.drawing, draft.user_id === input.partnerUserId)
      : false;
    if (gated && draft.drawing && !used) return refuseEncryption();
    const instanceId = pending.get(draft.user_id);
    if (instanceId) {
      await ctx.db.patch(draft._id, withUpdatedAt({
        gift_couple_id: input.coupleId,
        gift_partner_id: draft.user_id === input.creatorUserId ? input.partnerUserId : input.creatorUserId,
        gift_instance_id: instanceId,
        gift_answer_id: newUuid(),
        drawing: undefined,
        started_on: undefined,
      }));
    } else {
      // Losing the pinned version must not silently discard a protected answer.
      if (draft.answer_revision) return refuseEncryption();
      await ctx.db.delete(draft._id);
    }
    if (draft.drawing && !used) {
      await queueOrphanedMediaAssetForDelete(ctx, draft.drawing.media_asset_id);
    }
  }
}
