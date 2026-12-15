import { readerMutation, readerQuery } from "./lib/protectedReader";
import { v } from "convex/values";
import { mutation } from "./lib/functions";
import { requireUserId } from "./lib/auth";
import { assertNoPendingAccountDeletion } from "./lib/accountDeletion";
import { canAccessCoupleContent, isActiveCoupleMember } from "./lib/access";
import { clientOperationArgs, toClientOperation } from "./lib/clientOperationArgs";
import { isSupersededClientOperation, runClientOperation } from "./lib/clientOperations";
import { assertStartedOnNotInFuture } from "./lib/coupleDays";
import { getByUuid, withUpdatedAt } from "./lib/db";
import { fail } from "./lib/errors";
import { insertDailyAnswer, parseAnswerPayload, submitDailyAnswer, updateDailyAnswerText } from "./lib/dailyAnswers";
import { verifyAnswerProtection } from "./lib/dailyAnswerProtection";
import { currentEncryptionEpoch, encryptionRequired, refuseEncryption, requireSealed } from "./lib/encryption";
import {
  assertFirstDayDraftAllowed,
  ensureFirstDayDraft,
  findFirstDayDraft,
  findPairedFirstDayQuestion,
  firstDayDraftJson,
  firstDayDrawingPath,
  hasProtectedFirstDayAnswer,
  hasProtectedFirstDayDrawing,
  pairedSaveDraft,
  pendingFirstDayAnswer,
  pickFirstDayQuestionVersion,
} from "./lib/firstDay";
import { optionalDateArg, timestampArg, uuidArg } from "./lib/ids";
import { queueOrphanedMediaAssetForDelete } from "./lib/mediaOrphans";
import { btrim, charLength } from "./lib/text";
import { nowIso } from "./lib/time";
import {
  isUsableWidgetPayloadAsset,
  parseWidgetDrawingPayload,
  requireWidgetProtection,
  widgetDrawingPayloadArgs,
  widgetDrawingPayloadHashFields,
} from "./lib/widgetDrawings";

/**
 * A person's first day before they have a partner: the start date, an answer to the couple's
 * first daily question, and the first widget drawing. The inviter makes it while they wait, and
 * an invited partner who took the inviter's path by mistake makes it too. Everything waits in the caller's
 * `first_day_drafts` row until `pairing:accept_pairing_invite` merges both people's drafts into
 * couple content (lib/firstDay.ts). Personal answers wait for the owner's verified grant.
 */

/**
 * Creates the caller's draft and picks its question once. Returns what `get_first_day_draft`
 * returns.
 */
export const start_first_day_draft = readerMutation("firstDay:start_first_day_draft", {
  args: {},
  handler: async (ctx) => {
    const userId = await requireUserId(ctx);
    await assertFirstDayDraftAllowed(ctx, userId, { entitled: false });
    const draft = await ensureFirstDayDraft(ctx, userId);
    if (draft.question_version_id !== undefined) return await firstDayDraftJson(ctx, draft);
    if (draft.answer && await encryptionRequired(ctx, userId)) return refuseEncryption();
    await ctx.db.patch(draft._id, withUpdatedAt({ question_version_id: await pickFirstDayQuestionVersion(ctx) }));
    return await firstDayDraftJson(ctx, (await ctx.db.get(draft._id))!);
  },
});

/**
 * The caller's draft: `{ started_on, question, drawing, updated_at }`, or null before
 * the first write. `question` has the prompt and the saved answer, null before it is picked.
 * `drawing` is `{ media_asset_id, revision_id, saved_at, bounds }`. The widget extension shows
 * it while the caller has no couple. Its drawing-only query omits the date and the personal answer.
 */
export const get_first_day_draft = readerQuery("firstDay:get_first_day_draft", {
  args: { p_drawing_only: v.optional(v.boolean()) },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const draft = await findFirstDayDraft(ctx, userId);
    if (!draft) return null;
    return firstDayDraftJson(ctx, draft, args.p_drawing_only);
  },
});

/** Saves when the couple got together, or clears it with null. Works before the paywall. */
export const set_first_day_started_on = mutation({
  args: { p_started_on: v.union(v.null(), v.string()), ...clientOperationArgs },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const startedOn = optionalDateArg(args.p_started_on);
    if (startedOn !== undefined) await assertStartedOnNotInFuture(ctx, userId, startedOn);
    const input = toClientOperation(args, {
      kind: "set_first_day_started_on",
      scope: `first_day_draft:${userId}:started_on`,
      request: { kind: "set_first_day_started_on", started_on: startedOn ?? "unset" },
    });
    await runClientOperation(ctx, userId, input, async () => {
      await assertFirstDayDraftAllowed(ctx, userId, { entitled: false });
      if (await isSupersededClientOperation(ctx, userId, input)) return null;
      const draft = await ensureFirstDayDraft(ctx, userId);
      await ctx.db.patch(draft._id, withUpdatedAt({ started_on: startedOn }));
      return null;
    });
    return null;
  },
});

/** Only for an explicit save from a composer that stayed open while the partner joined. */
export const get_paired_first_day_target = readerQuery("firstDay:get_paired_first_day_target", {
  args: { p_question_version_id: v.string() },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const instance = await findPairedFirstDayQuestion(ctx, userId, uuidArg(args.p_question_version_id));
    if (!instance || !(await canAccessCoupleContent(ctx, userId, instance.couple_id)) ||
        !(await currentEncryptionEpoch(ctx, instance.couple_id))?.accepted_by) return null;
    const own = await ctx.db.query("daily_question_answers")
      .withIndex("by_instance_id_user_id", q => q.eq("instance_id", instance.id).eq("user_id", userId)).unique();
    const draft = await pairedSaveDraft(ctx, userId, instance.couple_id);
    if (draft && (draft.gift_instance_id !== instance.id || !hasProtectedFirstDayAnswer(draft))) return null;
    return {
      couple_id: instance.couple_id, instance_id: instance.id,
      answer_id: own?.id ?? draft?.gift_answer_id ?? null, previous_revision: own?.answer_revision ?? null,
    };
  },
});

/** A saved draft stays personal. A new, explicitly paired write must be signed for that instance. */
export const save_first_day_answer = readerMutation("firstDay:save_first_day_answer", {
  args: {
    p_question_version_id: v.string(), p_text: v.string(), ...clientOperationArgs,
    p_instance_id: v.optional(v.string()), p_answer_id: v.optional(v.string()),
    p_previous_revision: v.optional(v.string()), p_edit_proof: v.optional(v.string()),
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const versionId = uuidArg(args.p_question_version_id);
    const encrypted = await encryptionRequired(ctx, userId);
    const revision = uuidArg(args.p_client_operation_id);
    const body = encrypted ? args.p_text : btrim(args.p_text);
    const signedPair = args.p_instance_id !== undefined || args.p_answer_id !== undefined ||
      args.p_previous_revision !== undefined || args.p_edit_proof !== undefined;
    if (signedPair) {
      if (!encrypted || !args.p_instance_id || !args.p_answer_id ||
          (args.p_previous_revision === undefined) !== (args.p_edit_proof === undefined)) return refuseEncryption();
    } else if (encrypted) {
      const header = await requireSealed(ctx, body, {
        userId, coupleId: null, kind: "first_day_answer", object: versionId, revision, audience: "p", maxBytes: 8_000,
      });
      if (header.size === 0) return refuseEncryption();
    } else {
      if (body.trimStart().startsWith("p1.")) return refuseEncryption();
      if (body === "") fail("23514", "answer text is required");
      if (charLength(body) > 2000) fail("23514", "answer text is too long");
    }
    const pairedQuestion = !encrypted || signedPair ? await findPairedFirstDayQuestion(ctx, userId, versionId) : null;
    if (signedPair && pairedQuestion?.id !== uuidArg(args.p_instance_id!)) return refuseEncryption();
    if (pairedQuestion) {
      await assertNoPendingAccountDeletion(ctx, userId);
      const operation = {
        clientOperationId: revision,
        clientId: uuidArg(args.p_client_id),
        clientSequence: args.p_client_sequence,
        localCreatedAt: timestampArg(args.p_local_created_at),
      };
      if (signedPair) {
        const answerId = uuidArg(args.p_answer_id!);
        const draft = await pairedSaveDraft(ctx, userId, pairedQuestion.couple_id);
        if (draft && (!hasProtectedFirstDayAnswer(draft) || draft.gift_instance_id !== pairedQuestion.id ||
            draft.gift_answer_id !== answerId ||
            draft.gift_couple_id !== pairedQuestion.couple_id)) return refuseEncryption();
        if (args.p_previous_revision !== undefined) {
          await updateDailyAnswerText(ctx, userId, pairedQuestion.id, body, operation, {
            answerId, previous: uuidArg(args.p_previous_revision), proof: args.p_edit_proof!,
          });
        } else {
          await submitDailyAnswer(ctx, userId, pairedQuestion.id, { answer_id: answerId, text: body }, operation);
        }
        if (draft) await ctx.db.delete(draft._id);
        return null;
      }
      const ownAnswer = await ctx.db
        .query("daily_question_answers")
        .withIndex("by_instance_id_user_id", (q) => q.eq("instance_id", pairedQuestion.id).eq("user_id", userId))
        .unique();
      if (ownAnswer) {
        await updateDailyAnswerText(ctx, userId, pairedQuestion.id, body, operation);
      } else {
        await submitDailyAnswer(ctx, userId, pairedQuestion.id, { text: body }, operation);
      }
      return null;
    }
    const input = toClientOperation(args, {
      kind: "save_first_day_answer",
      scope: `first_day_draft:${userId}:answer:${versionId}`,
      request: { kind: "save_first_day_answer", question_version_id: versionId, text: body },
    });
    await runClientOperation(ctx, userId, input, async () => {
      await assertFirstDayDraftAllowed(ctx, userId, { entitled: false });
      if (await isSupersededClientOperation(ctx, userId, input)) return null;
      const draft = await findFirstDayDraft(ctx, userId);
      if (!draft || draft.question_version_id !== versionId) {
        return fail("22023", "first day question was not found");
      }
      if (draft.gift_couple_id || (encrypted && draft.answer && !hasProtectedFirstDayAnswer(draft))) return refuseEncryption();
      await ctx.db.patch(draft._id, withUpdatedAt({
        answer: { body, answered_at: nowIso() }, answer_revision: encrypted ? revision : undefined,
      }));
      return null;
    });
    return null;
  },
});

/** The owner can resume this grant on another verified installation, even after the first day ended. */
export const get_pending_first_day_answer = readerQuery("firstDay:get_pending_first_day_answer", {
  args: {},
  handler: async (ctx) => (await pendingFirstDayAnswer(ctx, await requireUserId(ctx)))?.gift ?? null,
});

/** Consume only the pinned revision and only once. Never copy a personal envelope into a couple row. */
export const grant_first_day_answer = readerMutation("firstDay:grant_first_day_answer", {
  args: {
    p_couple_id: v.string(), p_partner_user_id: v.string(), p_instance_id: v.string(),
    p_answer_id: v.string(), p_answer_revision: v.string(), p_text: v.string(),
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    await assertNoPendingAccountDeletion(ctx, userId);
    const coupleId = uuidArg(args.p_couple_id);
    const partnerId = uuidArg(args.p_partner_user_id);
    const instanceId = uuidArg(args.p_instance_id);
    const answerId = uuidArg(args.p_answer_id);
    const revision = uuidArg(args.p_answer_revision);
    const body = { answer_id: answerId, text: args.p_text };
    const protection = await verifyAnswerProtection(ctx, userId, body, revision, { instanceId });
    if (!protection || partnerId === userId || !(await isActiveCoupleMember(ctx, partnerId, coupleId)) ||
        !(await isActiveCoupleMember(ctx, userId, coupleId))) return refuseEncryption();
    const pending = await pendingFirstDayAnswer(ctx, userId);
    if (!pending) {
      const previous = await getByUuid(ctx, "daily_question_answers", answerId);
      if (previous?.user_id === userId && previous.instance_id === instanceId && previous.answer_revision === revision &&
          previous.sealed_text === args.p_text) return null;
      return refuseEncryption();
    }
    const { gift, instance, draft } = pending;
    if (gift.couple_id !== coupleId || gift.partner_user_id !== partnerId || gift.instance_id !== instanceId ||
        gift.answer_id !== answerId || gift.answer_revision !== revision) return refuseEncryption();
    const parsed = await parseAnswerPayload(ctx, userId, instance, body, protection);
    await insertDailyAnswer(ctx, {
      ...parsed, userId, instance, notifyPartner: false, answeredAt: draft.updated_at,
    });
    await ctx.db.delete(draft._id);
    return null;
  },
});

/**
 * Saves the caller's first widget drawing, replacing an earlier one. The payload is a
 * `widget_drawing_payload` upload reserved with `p_path_context: { first_day_draft: true }`
 * and no couple. Its reserved parent id is the revision id the drawing keeps on the couple's
 * canvas. Returns `{ revision_id, media_asset_id, saved_at }`.
 */
export const save_first_day_drawing = readerMutation("firstDay:save_first_day_drawing", {
  args: {
    ...widgetDrawingPayloadArgs, ...clientOperationArgs,
    p_expected_revision: v.optional(v.union(v.null(), v.string())),
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const assetId = uuidArg(args.p_payload_media_asset_id);
    const payload = parseWidgetDrawingPayload(args);
    await requireWidgetProtection(ctx, userId, assetId, payload, uuidArg(args.p_client_operation_id));
    const input = toClientOperation(args, {
      kind: "save_first_day_drawing",
      scope: `first_day_draft:${userId}:drawing`,
      request: ["save_first_day_drawing", assetId, ...widgetDrawingPayloadHashFields(payload)],
    });
    return await runClientOperation(ctx, userId, input, async () => {
      await assertFirstDayDraftAllowed(ctx, userId, { entitled: true });
      const draft = await ensureFirstDayDraft(ctx, userId);
      const current = draft.drawing;
      if (current && await encryptionRequired(ctx, userId) && !(await hasProtectedFirstDayDrawing(ctx, draft))) {
        return refuseEncryption();
      }
      // Only automatic retries carry this precondition. A committed replay has already
      // returned its original receipt, even if the owner edited their drawing afterwards.
      if (args.p_expected_revision !== undefined) {
        const expected = args.p_expected_revision === null ? null : uuidArg(args.p_expected_revision);
        if ((current?.revision_id ?? null) !== expected) return fail("23505", "first drawing changed");
      }
      if (current && (await isSupersededClientOperation(ctx, userId, input))) {
        return { revision_id: current.revision_id, media_asset_id: current.media_asset_id, saved_at: current.saved_at };
      }
      const asset = await getByUuid(ctx, "media_assets", assetId);
      if (!asset) return fail("22023", "widget drawing payload asset was not found");
      const revisionId = asset.reserved_parent_id;
      const storagePath = firstDayDrawingPath(userId, revisionId, asset.encrypted_descriptor ? "bin" : "pkdrawing");
      if (!isUsableWidgetPayloadAsset(asset, { ownerUserId: userId, coupleId: undefined, storagePath, payload })) {
        fail("23514", "widget drawing payload asset is not usable");
      }
      const previousAssetId = current?.media_asset_id;
      const savedAt = nowIso();
      await ctx.db.patch(
        draft._id,
        withUpdatedAt({
          drawing: {
            media_asset_id: asset.id,
            revision_id: revisionId,
            payload_bytes: payload.payloadBytes,
            uncompressed_bytes: payload.uncompressedBytes,
            compression: payload.compression,
            stroke_count: payload.strokeCount,
            point_count: payload.pointCount,
            bounds: payload.bounds,
            sha256: payload.sha256,
            client_decode_validated_at: payload.validatedAt,
            client_renderer_version: payload.rendererVersion,
            client_validation_version: payload.validationVersion,
            saved_at: savedAt,
          },
        }),
      );
      if (previousAssetId !== undefined && previousAssetId !== asset.id) {
        await queueOrphanedMediaAssetForDelete(ctx, previousAssetId);
      }
      return { revision_id: revisionId, media_asset_id: asset.id, saved_at: savedAt };
    });
  },
});
