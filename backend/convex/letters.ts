import { readerMutation, readerQuery } from "./lib/protectedReader";
import { type Infer, type ObjectType, v } from "convex/values";
import { internal } from "./_generated/api";
import type { Doc } from "./_generated/dataModel";
import { internalMutation, query } from "./_generated/server";
import { mutation } from "./lib/functions";
import { getCoupleIdForOwnRemoval, getCurrentEntitledCoupleId, listActiveMembers } from "./lib/access";
import { assertNoPendingAccountDeletion } from "./lib/accountDeletion";
import { requireUserId } from "./lib/auth";
import { clientOperationArgs, toClientOperation } from "./lib/clientOperationArgs";
import { runClientOperation } from "./lib/clientOperations";
import { getByUuid, type ReaderCtx, type WriterCtx } from "./lib/db";
import { refuseEncryption, requireSealed } from "./lib/encryption";
import { fail } from "./lib/errors";
import { dateArg, optionalTimestampArg, optionalUuidArg, timestampArg, uuidArg } from "./lib/ids";
import { isPaused, locationPreference, morningLetterTimeZone, sharesLocationAsPartnerSees } from "./lib/locationPause";
import {
  deliverAtFor,
  DUE_LETTER_PAGE,
  goodbyeLetterTime,
  LETTER_DELIVERY_KINDS,
  LETTER_OCCASION_BYTES,
  MAILBOX_FIRST_PAGE,
  MAX_LETTER_BODY_CODE_POINTS,
  MAX_LETTER_WAIT_MS,
  MAX_LETTERS_FOR_LATER,
  MAX_OLDER_PAGE,
  MAX_WAITING_LETTERS,
  nextLetterState,
  VISIT_SWEEP_DAYS,
  visitLettersWrittenBefore,
  visitLetterTime,
  type LetterDelivery,
  type LetterGoodbye,
} from "./lib/letters";
import { isUsableMediaAsset } from "./lib/mediaAssetState";
import { requireMediaProtection } from "./lib/mediaEncryption";
import { queueOrphanedMediaAssetForDelete } from "./lib/mediaOrphans";
import { enqueueLetterNotification, listActiveUserDevices } from "./lib/notifications";
import { consumeRateLimit } from "./lib/rateLimits";
import { resolveMemberStreakTimeZone } from "./lib/streakDeadlines";
import { addDaysToDate, nowIso, validTimeZoneOrUtc } from "./lib/time";
import { isCoupleTogetherAt, todayOnStreakClock } from "./lib/together";
import { MAX_OPEN_VISITS_PER_COUPLE, MAX_VISIT_DAYS, openVisits, RECENT_ENDED_VISITS, recentVisits, visitsTogether } from "./lib/visits";

/**
 * Sent as true by every app that knows `open_when` letters. Apps before 1.0.2 fail to read a
 * `delivery_kind` they don't know, and their whole mailbox with it, so without this flag no
 * answer holds a sealed one or names the kind of an opened one, and none can be opened.
 */
const openWhenArg = { p_open_when: v.optional(v.boolean()) };

/** Who reads a letter, whether they may see times on their partner's clock, and `openWhenArg`. */
type LetterViewer = { id: string; seesPartnerClock: boolean; takesOpenWhen: boolean };

/** Without a zone saved at the pause, even a morning letter's arrival would reveal a new zone. */
function showsPartnerClock(preference: Doc<"location_sharing_preferences"> | null): boolean {
  return sharesLocationAsPartnerSees(preference) && (!isPaused(preference) || preference?.paused_time_zone_id !== undefined);
}

/**
 * The caller as a letter reader. The partner's clock shows only while the partner shares their
 * location, read as the map reads it so a pause stays hidden, as `partner_time_zone_id` in
 * `get_letter_delivery_options` does.
 */
async function letterViewer(
  ctx: ReaderCtx, coupleId: string, userId: string, args: { p_open_when?: boolean },
): Promise<LetterViewer> {
  const partnerId = await partnerOf(ctx, coupleId, userId);
  return {
    id: userId,
    takesOpenWhen: args.p_open_when === true,
    seesPartnerClock: partnerId !== null && showsPartnerClock(await locationPreference(ctx, coupleId, partnerId)),
  };
}

/**
 * The letter as `viewer` may see it, or null when they may not see it at all. The author sees
 * every letter they wrote. The recipient never sees a sealed letter, and sees a delivered one
 * only as arrived, without its words, card, image or written time, until they open it. A morning
 * letter arrives at 08:00 on the recipient's clock and a letter for the next meeting on a visit's
 * evening on it, so the author gets neither time while the recipient's clock is hidden. When a
 * visit moved a hidden letter, the author also gets the time they asked for (`asked_deliver_at`).
 *
 * A sealed `open_when` letter is the exception for its recipient: they get its envelope, which is
 * who wrote it and what stands on it (`occasion`), with the revision that text is sealed for. An
 * app that doesn't know these letters gets no sealed one, not even its author's, because saving a
 * change from there would turn it into another kind. It shows an opened one as any opened letter.
 */
function letterForViewer(row: Doc<"letters">, viewer: LetterViewer) {
  if (row.deleted_at !== undefined) return null;
  const isAuthor = row.author_user_id === viewer.id;
  const isOpenWhen = row.delivery_kind === "open_when";
  const showsEnvelope = isOpenWhen && row.state === "sealed" && viewer.takesOpenWhen;
  if (isOpenWhen && row.state === "sealed" && !showsEnvelope) return null;
  if (!isAuthor && (row.recipient_user_id !== viewer.id || (row.state === "sealed" && !showsEnvelope) ||
      row.moderation_status !== "visible")) {
    return null;
  }
  const showsContent = isAuthor || row.state === "opened";
  const hidesRecipientClock = isAuthor && !viewer.seesPartnerClock && (row.delivery_kind === "morning" || row.delivery_kind === "together");
  return {
    id: row.id,
    author_user_id: row.author_user_id,
    recipient_user_id: row.recipient_user_id,
    ...((showsContent || showsEnvelope) && row.content_revision ? { content_revision: row.content_revision } : {}),
    ...(isOpenWhen && viewer.takesOpenWhen && row.occasion ? { occasion: row.occasion } : {}),
    template_key: showsContent ? row.sealed_template ?? null : null,
    body: showsContent ? row.body ?? null : null,
    media_asset_id: showsContent ? row.media_asset_id ?? null : null,
    delivery_kind: isOpenWhen ? (viewer.takesOpenWhen ? row.delivery_kind : null) : isAuthor ? row.delivery_kind : null,
    deliver_at: isAuthor && !hidesRecipientClock ? row.deliver_at ?? null : null,
    ...(isAuthor && row.goodbye && row.goodbye.asked_at !== row.deliver_at ? { asked_deliver_at: row.goodbye.asked_at } : {}),
    state: row.state,
    delivered_at: hidesRecipientClock ? null : row.delivered_at ?? null,
    opened_at: row.opened_at ?? null,
    created_at: showsContent ? row.created_at : null,
  };
}

async function partnerOf(ctx: ReaderCtx, coupleId: string, userId: string): Promise<string | null> {
  const members = await listActiveMembers(ctx, coupleId);
  return members.find((member) => member.user_id !== userId)?.user_id ?? null;
}

/** True while the couple is active and both of the letter's people are still in it. */
async function bothStillTogether(ctx: ReaderCtx, letter: Doc<"letters">): Promise<boolean> {
  const members = await listActiveMembers(ctx, letter.couple_id);
  return [letter.author_user_id, letter.recipient_user_id].every((userId) =>
    members.some((member) => member.user_id === userId));
}

type MailboxList = "received" | "sent";
type LetterCursor = { at: string; id: string };

/**
 * One page of a mailbox list, newest first. The received list is in the order the letters
 * arrived, and holds only delivered and opened letters. The sent list is in the order they were
 * written. `before` is the last letter of the page before. `next_before` is null on the last page.
 */
async function letterPage(
  ctx: ReaderCtx,
  coupleId: string,
  viewer: LetterViewer,
  list: MailboxList,
  before: LetterCursor | null,
  limit: number,
) {
  const rows = list === "received"
    ? ctx.db.query("letters").withIndex("by_couple_id_recipient_user_id_deleted_at_delivered_at_id", (q) => {
      const live = q.eq("couple_id", coupleId).eq("recipient_user_id", viewer.id).eq("deleted_at", undefined);
      return before === null ? live.gte("delivered_at", "") : live.gte("delivered_at", "").lte("delivered_at", before.at);
    })
    : ctx.db.query("letters").withIndex("by_couple_id_author_user_id_deleted_at_created_at_id", (q) => {
      const live = q.eq("couple_id", coupleId).eq("author_user_id", viewer.id).eq("deleted_at", undefined);
      return before === null ? live : live.lte("created_at", before.at);
    });
  const page: NonNullable<ReturnType<typeof letterForViewer>>[] = [];
  let next_before: LetterCursor | null = null;
  for await (const row of rows.order("desc")) {
    const at = (list === "received" ? row.delivered_at : row.created_at) ?? "";
    // Letters that share the cursor's millisecond sort by id, so skip the ones already sent.
    if (before !== null && at === before.at && row.id >= before.id) continue;
    // The cursor names the last letter on the page, so a letter hidden from the reader never reaches it.
    const letter = letterForViewer(row, viewer);
    if (letter === null) continue;
    if (page.length === limit) {
      const last = page[limit - 1];
      next_before = { at: (list === "received" ? last.delivered_at : last.created_at) ?? "", id: last.id };
      break;
    }
    page.push(letter);
  }
  return { letters: page, next_before };
}

/** The `open_when` letters `recipientId` hasn't opened, oldest first. */
const lettersForLater = (ctx: ReaderCtx, coupleId: string, recipientId: string) =>
  ctx.db
    .query("letters")
    .withIndex("by_couple_id_recipient_user_id_delivery_kind_state_deleted_at", (q) =>
      q.eq("couple_id", coupleId).eq("recipient_user_id", recipientId).eq("delivery_kind", "open_when")
        .eq("state", "sealed").eq("deleted_at", undefined))
    .take(MAX_LETTERS_FOR_LATER);

/**
 * The caller's Mail for the Us tab card, the badge and the top of the mailbox. It holds the
 * letters that arrived and wait to be opened (oldest first, at most 50), and the newest page of
 * the received and the sent list. `get_older_letters` reads further back. It reads no clock and no
 * device. A letter appears for the recipient when it is delivered, and a sealed letter is outside
 * every range the recipient reads, except that an app that asks with `p_open_when` also gets the
 * envelopes of the `open_when` letters they haven't opened (`for_later`, oldest first). Fails with
 * `42501` without an entitled couple.
 */
export const get_letters = readerQuery("letters:get_letters", {
  args: openWhenArg,
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const waiting = await ctx.db
      .query("letters")
      .withIndex("by_couple_id_recipient_user_id_deleted_at_state_delivered_at", (q) =>
        q.eq("couple_id", coupleId).eq("recipient_user_id", userId).eq("deleted_at", undefined).eq("state", "delivered"))
      .take(MAX_WAITING_LETTERS);
    const viewer = await letterViewer(ctx, coupleId, userId, args);
    const forLater = viewer.takesOpenWhen
      ? await lettersForLater(ctx, coupleId, userId)
      : null;
    return {
      ...(forLater ? { for_later: forLater.flatMap((row) => letterForViewer(row, viewer) ?? []) } : {}),
      waiting: waiting.flatMap((row) => letterForViewer(row, viewer) ?? []),
      received: await letterPage(ctx, coupleId, viewer, "received", null, MAILBOX_FIRST_PAGE),
      sent: await letterPage(ctx, coupleId, viewer, "sent", null, MAILBOX_FIRST_PAGE),
    };
  },
});

/**
 * The page of the `p_list` mailbox list (`received` or `sent`) after the letter at `p_before_at`
 * with id `p_before_id`, as `next_before` of the page before gave them. At most 50 letters, in the
 * shape of a `get_letters` list. Fails with `42501` without an entitled couple.
 */
export const get_older_letters = readerQuery("letters:get_older_letters", {
  args: { p_list: v.string(), p_before_at: v.string(), p_before_id: v.string(), p_limit: v.number(), ...openWhenArg },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    if (args.p_list !== "received" && args.p_list !== "sent") return fail("23514", "mailbox list is not supported");
    if (!Number.isFinite(args.p_limit) || args.p_limit < 1) return fail("23514", "limit must be 1 or more");
    const before = { at: timestampArg(args.p_before_at), id: uuidArg(args.p_before_id) };
    const viewer = await letterViewer(ctx, coupleId, userId, args);
    return await letterPage(ctx, coupleId, viewer, args.p_list, before, Math.min(Math.floor(args.p_limit), MAX_OLDER_PAGE));
  },
});

/**
 * How a letter for the next meeting to `recipientId`, written at `now`, could arrive. The next
 * visit is the first one that starts after today, and `next_visit_start_date` names it only when
 * its evening would bring the letter on (`visitLetterTime`). Otherwise `next_visit_too_soon` is
 * true. Sharing is read as the map reads it, so a partner's pause changes nothing here.
 */
async function meetingOptions(ctx: ReaderCtx, coupleId: string, recipientId: string | null, now: string) {
  const members = await listActiveMembers(ctx, coupleId);
  const today = await todayOnStreakClock(ctx, coupleId, now);
  const next = (await openVisits(ctx, coupleId, today))
    .filter((visit) => visit.start_date > today)
    .reduce<Doc<"visits"> | null>((first, visit) => (first === null || visit.start_date < first.start_date ? visit : first), null);
  const evening = next === null || recipientId === null
    ? null
    : visitLetterTime(next, await resolveMemberStreakTimeZone(ctx, recipientId));
  const counts = next !== null && evening !== null && now < evening;
  const sharing = await Promise.all(members.map((member) =>
    ctx.db
      .query("location_sharing_preferences")
      .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", coupleId).eq("user_id", member.user_id))
      .unique()));
  return {
    together_now: await isCoupleTogetherAt(ctx, coupleId, now),
    next_visit_start_date: counts ? next.start_date : null,
    next_visit_too_soon: next !== null && !counts,
    both_share_location: members.length === 2 && sharing.every(sharesLocationAsPartnerSees),
  };
}

/** A letter for the next meeting can be sent while apart, with a visit ahead or both sharing location. */
const offersMeetingLetter = (options: Awaited<ReturnType<typeof meetingOptions>>) =>
  !options.together_now && (options.next_visit_start_date !== null || options.both_share_location);

/**
 * Whether an `open_when` envelope would show on one of `userId`'s devices. Signing out turns a
 * device off, so without an active one the device seen last answers. Someone without any device
 * can't be told apart from someone who updated, so they count as yes.
 */
async function takesOpenWhen(ctx: ReaderCtx, userId: string): Promise<boolean> {
  const active = await listActiveUserDevices(ctx, userId);
  if (active.length > 0) return active.some((device) => device.takes_open_when === true);
  const off = await ctx.db
    .query("user_devices")
    .withIndex("by_user_id_disabled_at", (q) => q.eq("user_id", userId).gt("disabled_at", ""))
    .collect();
  const last = off.reduce<Doc<"user_devices"> | null>(
    (latest, device) => (latest === null || device.last_seen_at > latest.last_seen_at ? device : latest), null);
  return last === null || last.takes_open_when === true;
}

/** Fails unless `recipientId` can be given one more `open_when` letter and would see its envelope. */
async function assertTakesOneForLater(ctx: ReaderCtx, coupleId: string, recipientId: string) {
  if (!(await takesOpenWhen(ctx, recipientId))) {
    return fail("55000", "the partner's app does not show letters for later yet");
  }
  if ((await lettersForLater(ctx, coupleId, recipientId)).length >= MAX_LETTERS_FOR_LATER) {
    return fail("54000", "too many letters for later are waiting");
  }
}

/**
 * What the composer's delivery step needs at `p_now`, the phone's time, read once when it opens.
 * `partner_time_zone_id` is the zone the partner's morning letters follow, null without a
 * partner and while the partner does not share their location, since a time zone says roughly
 * where they are. A pause keeps the zone from before it, because the author must not learn of the
 * pause (`morningLetterTimeZone`). `send_letter` works the time out again when the letter goes. `partner_birthday`
 * (`YYYY-MM-DD`) is the partner's birthday from Settings, which a birthday card is set to arrive
 * on, null when nobody saved it. `together_now`,
 * `next_visit_start_date`, `next_visit_too_soon` and `both_share_location` say whether a letter
 * for the next meeting can be sent (`offersMeetingLetter`) and how it would arrive
 * (`meetingOptions`). `takes_open_when` is false while the partner's app is too old to show an
 * `open_when` envelope. Fails with `42501` without an entitled couple.
 */
export const get_letter_delivery_options = query({
  args: { p_now: v.string() },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const now = timestampArg(args.p_now);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const partner = (await listActiveMembers(ctx, coupleId)).find((member) => member.user_id !== userId);
    const partnerSharing = partner === undefined ? null : await locationPreference(ctx, coupleId, partner.user_id);
    return {
      partner_time_zone_id:
        partner !== undefined && showsPartnerClock(partnerSharing) ? await morningLetterTimeZone(ctx, coupleId, partner.user_id) : null,
      partner_birthday: partner?.birthday ?? null,
      takes_open_when: partner !== undefined && (await takesOpenWhen(ctx, partner.user_id)),
      ...(await meetingOptions(ctx, coupleId, partner?.user_id ?? null, now)),
    };
  },
});

function parseDelivery(kind: string, deliverAt: string | null | undefined, nowMs: number): LetterDelivery {
  switch (LETTER_DELIVERY_KINDS.find((known) => known === kind)) {
    case "now":
      return { kind: "now" };
    case "morning":
      return { kind: "morning" };
    case "together":
      return { kind: "together" };
    case "open_when":
      return { kind: "open_when" };
    case "at": {
      const at = optionalTimestampArg(deliverAt) ?? fail("23514", "a letter for a set time needs the time");
      if (Date.parse(at) > nowMs + MAX_LETTER_WAIT_MS) fail("23514", "a letter can wait at most a year");
      return { kind: "at", at };
    }
    default:
      return fail("23514", "letter delivery is not supported");
  }
}

/** What an app that hides a letter during a visit says about it. The time asked for comes with the delivery. */
const goodbyeArg = v.object({
  visit_ids: v.array(v.string()), last_day: v.string(), time_zone: v.string(), author_time_zone: v.string(),
});

/** The sent goodbye in one form, so a retry that lists the visits in another order is the same write. */
function parseGoodbye(sent: Infer<typeof goodbyeArg>): Omit<LetterGoodbye, "asked_at"> {
  const visitIds = [...new Set(sent.visit_ids.map(uuidArg))].sort();
  if (visitIds.length === 0 || visitIds.length > MAX_OPEN_VISITS_PER_COUPLE + RECENT_ENDED_VISITS) {
    return fail("23514", "a hidden letter names the visits it waits for");
  }
  return {
    visit_ids: visitIds,
    last_day: dateArg(sent.last_day),
    time_zone: validTimeZoneOrUtc(sent.time_zone),
    author_time_zone: validTimeZoneOrUtc(sent.author_time_zone),
  };
}

/** Fails unless `assetId` is a usable `letter_image` upload of `userId`'s, reserved for the letter `letterId`. */
async function assertLetterImage(ctx: ReaderCtx, assetId: string, userId: string, coupleId: string, letterId: string) {
  const asset = await getByUuid(ctx, "media_assets", assetId);
  if (!asset || asset.owner_user_id !== userId || asset.couple_id !== coupleId) {
    return fail("42501", "letter image is not available");
  }
  if (
    asset.upload_purpose !== "letter_image" ||
    asset.media_type !== "image" ||
    asset.reserved_parent_kind !== "letter" ||
    asset.reserved_parent_id !== letterId ||
    !isUsableMediaAsset(asset)
  ) {
    return fail("23514", "letter image is not usable");
  }
  await requireMediaProtection(ctx, userId, asset);
}

const letterWriteArgs = {
  p_letter_id: v.string(),
  p_template_key: v.string(),
  p_body: v.string(),
  p_media_asset_id: v.optional(v.union(v.null(), v.string())),
  p_delivery_kind: v.string(),
  p_deliver_at: v.optional(v.union(v.null(), v.string())),
  p_delivery_proof: v.optional(v.string()),
  // What stands on the envelope of an `open_when` letter, and only of one.
  p_occasion: v.optional(v.string()),
  // Only with an `at` letter that was hidden during a visit. It can only make the letter arrive
  // later, so it is not part of the signed delivery rule.
  p_goodbye: v.optional(goodbyeArg),
  ...openWhenArg,
  ...clientOperationArgs,
};

/** The scheduler needs the delivery rule. The author's signature binds it to this write and photo. */
async function letterWrite(ctx: ReaderCtx, userId: string, action: "send" | "edit", args: ObjectType<typeof letterWriteArgs>) {
  const letterId = uuidArg(args.p_letter_id);
  const assetId = optionalUuidArg(args.p_media_asset_id);
  const nowMs = Date.now();
  const delivery = parseDelivery(args.p_delivery_kind, args.p_deliver_at, nowMs);
  const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
  const revision = uuidArg(args.p_client_operation_id);
  if (args.p_goodbye && delivery.kind !== "at") return fail("23514", "only a letter with a set time waits for the end of a visit");
  const goodbye = args.p_goodbye && parseGoodbye(args.p_goodbye);
  if (!args.p_delivery_proof || (delivery.kind !== "at" && args.p_deliver_at != null) ||
      (delivery.kind === "open_when") !== (args.p_occasion !== undefined)) return refuseEncryption();
  const expected = { userId, coupleId, object: letterId, revision, audience: "g" as const };
  const when = delivery.kind === "at" ? Date.parse(delivery.at) : "-";
  const intent = [letterId, action, delivery.kind, when, assetId ?? "-"].join(":");
  const [body, card, proof, occasion] = await Promise.all([
    requireSealed(ctx, args.p_body, { ...expected, kind: "letter_body", maxBytes: MAX_LETTER_BODY_CODE_POINTS * 4 }),
    requireSealed(ctx, args.p_template_key, { ...expected, kind: "letter_template", maxBytes: 16 }),
    requireSealed(ctx, args.p_delivery_proof, { ...expected, kind: "letter_delivery", object: intent, maxBytes: 1 }),
    // Both partners read the envelope from the start, so it is shared and not withheld like the rest.
    args.p_occasion === undefined ? null : requireSealed(ctx, args.p_occasion, {
      ...expected, kind: "letter_occasion", audience: "s", maxBytes: LETTER_OCCASION_BYTES,
    }),
  ]);
  // All cards occupy the same number of bytes so their lengths don't identify the template.
  if (!body.size || card.size !== 16 || proof.size !== 1 ||
      body.device !== card.device || body.device !== proof.device ||
      (occasion !== null && (occasion.size !== LETTER_OCCASION_BYTES || occasion.device !== body.device))) return refuseEncryption();
  const content = {
    sealed_template: args.p_template_key,
    body: args.p_body,
    content_revision: revision,
  };
  const kind = `${action}_letter`;
  const input = toClientOperation(args, {
    kind, scope: `letter:${letterId}`,
    request: {
      kind, couple_id: coupleId, id: letterId, ...content, media_asset_id: assetId ?? null, delivery,
      delivery_proof: args.p_delivery_proof,
      ...(args.p_occasion === undefined ? {} : { occasion: args.p_occasion }),
      ...(goodbye === undefined ? {} : { goodbye }),
    },
  });
  // An edit to another kind takes the envelope's text away.
  return { coupleId, letterId, assetId, nowMs, delivery, goodbye, content: { ...content, occasion: args.p_occasion }, input };
}

/**
 * When a letter hidden during a visit arrives, as the couple's visits are now, and the visits that
 * decide it. Null when none of its visits is left, so a cancelled visit leaves its time alone. A
 * visit that ends more than a year from now is left out until it is closer. Visits in a row can go on
 * for many years, and the scheduler refuses a job more than five years ahead.
 */
async function goodbyeNow(ctx: ReaderCtx, coupleId: string, goodbye: LetterGoodbye) {
  const latest = addDaysToDate(nowIso().slice(0, 10), MAX_VISIT_DAYS);
  const visits = (await recentVisits(ctx, coupleId)).filter((visit) => visit.end_date <= latest);
  const stay = visitsTogether(visits, goodbye.visit_ids, goodbye.last_day);
  if (stay.length === 0) return null;
  const lastDay = stay.reduce((last, visit) => (visit.end_date > last ? visit.end_date : last), stay[0].end_date);
  return { at: goodbyeLetterTime(goodbye, lastDay), visitIds: stay.map((visit) => visit.id).sort() };
}

/**
 * What a save leaves on the letter: when it arrives and, for a hidden letter, what it waits for.
 * `letter` is the one being changed. An app that doesn't know hidden letters sends no goodbye, so the
 * letter's own stays while the letter keeps a set time. That app can then not bring it into the visit
 * either. A change that keeps the time a longer visit gave the letter keeps what its author asked for
 * too. Otherwise that time would count as picked for after the visit, and a new word would move the
 * letter another day.
 */
async function deliveryAfterSave(
  ctx: ReaderCtx, coupleId: string, delivery: LetterDelivery, deliverAt: string | null,
  sent: Omit<LetterGoodbye, "asked_at"> | undefined, letter?: Doc<"letters">,
) {
  const had = letter?.goodbye;
  const waitsFor = sent ?? had;
  if (delivery.kind !== "at" || deliverAt === null || !waitsFor) return { deliverAt, goodbye: undefined };
  const keepsTime = deliverAt === letter?.deliver_at && waitsFor.last_day === had?.last_day;
  const goodbye = had && keepsTime ? had : { ...waitsFor, asked_at: delivery.at };
  const now = await goodbyeNow(ctx, coupleId, goodbye);
  if (now === null || now.at <= Date.parse(deliverAt)) return { deliverAt, goodbye };
  return { deliverAt: new Date(now.at).toISOString(), goodbye: { ...goodbye, visit_ids: now.visitIds } };
}

/**
 * Moves a hidden letter to after its visit, when that now reaches past the letter's time. Only
 * ever later and never into the past, so a shorter or cancelled visit changes nothing. Returns
 * whether it moved.
 */
async function moveAfterVisit(ctx: WriterCtx, letter: Doc<"letters">): Promise<boolean> {
  if (letter.goodbye === undefined || letter.deliver_at === undefined) return false;
  const now = await goodbyeNow(ctx, letter.couple_id, letter.goodbye);
  if (now === null || now.at <= Math.max(Date.parse(letter.deliver_at), Date.now())) return false;
  const deliverAt = new Date(now.at).toISOString();
  await ctx.db.patch(letter._id, { deliver_at: deliverAt, goodbye: { ...letter.goodbye, visit_ids: now.visitIds } });
  await cancelDelivery(ctx, letter);
  await scheduleDelivery(ctx, letter, deliverAt);
  return true;
}

/**
 * Delivers a sealed letter that still exists while both partners are still together, and queues
 * the push in its own job, so a push that fails cannot undo the delivery. A hidden letter whose
 * visit is not over moves instead (`moveAfterVisit`). Every delivery passes here, so no late job,
 * sweep or save gets around that. Anything else writes nothing, so a second run, the sweep and the
 * scheduled job together still deliver once. Returns whether it delivered.
 */
async function deliverLetter(ctx: WriterCtx, letter: Doc<"letters">): Promise<boolean> {
  const state = letter.deleted_at === undefined ? nextLetterState(letter.state, "deliver") : null;
  if (state === null || !(await bothStillTogether(ctx, letter))) return false;
  if (await moveAfterVisit(ctx, letter)) return false;
  await ctx.db.patch(letter._id, { state, delivered_at: nowIso(), goodbye: undefined });
  await ctx.scheduler.runAfter(0, internal.letters.notify_letter_arrived, { letter_id: letter.id });
  return true;
}

/**
 * Delivers the letters `recipientId` gets at the couple's next meeting, a page at a time, or only
 * the ones that waited since before `writtenBefore` when it is set (`waits_since`). The caller decides that the partners met.
 * With no letter waiting this reads no document.
 */
export async function deliverMeetingLetters(
  ctx: WriterCtx,
  coupleId: string,
  recipientId: string,
  writtenBefore?: string,
): Promise<void> {
  const range = ctx.db
    .query("letters")
    .withIndex("by_couple_id_recipient_user_id_delivery_kind_state_deleted_at", (q) =>
      q.eq("couple_id", coupleId).eq("recipient_user_id", recipientId).eq("delivery_kind", "together")
        .eq("state", "sealed").eq("deleted_at", undefined));
  const waiting = await (writtenBefore === undefined
    ? range
    : range.filter((q) => q.lt(q.field("waits_since"), writtenBefore))).take(DUE_LETTER_PAGE);
  let delivered = 0;
  for (const letter of waiting) if (await deliverLetter(ctx, letter)) delivered += 1;
  // A delivered letter leaves the range, so a full page means more may wait.
  if (delivered === DUE_LETTER_PAGE) {
    await ctx.scheduler.runAfter(0, internal.letters.deliver_meeting_letters, {
      couple_id: coupleId,
      recipient_user_id: recipientId,
      ...(writtenBefore === undefined ? {} : { written_before: writtenBefore }),
    });
  }
}

/**
 * Delivers the letters for the next meeting that `visit` has brought on: for each partner who
 * has one waiting, the ones written before the visit's evening on that partner's clock as it is
 * now (`visitLetterTime`) and before its first day began everywhere (`visitLettersWrittenBefore`),
 * once that evening is no later than `now`. A visit whose first day was
 * set less than 20 hours before that evening brings nothing on, so the recipient alone cannot
 * bring a letter on without the author seeing the visit for that long. Reads a partner's devices
 * only when a letter waits for them.
 */
async function deliverVisitLetters(ctx: WriterCtx, visit: Doc<"visits">, now: string): Promise<void> {
  for (const member of await listActiveMembers(ctx, visit.couple_id)) {
    const waits = await ctx.db
      .query("letters")
      .withIndex("by_couple_id_recipient_user_id_delivery_kind_state_deleted_at", (q) =>
        q.eq("couple_id", visit.couple_id).eq("recipient_user_id", member.user_id).eq("delivery_kind", "together")
          .eq("state", "sealed").eq("deleted_at", undefined))
      .first();
    if (waits === null) continue;
    const at = visitLetterTime(visit, await resolveMemberStreakTimeZone(ctx, member.user_id));
    if (at !== null && at <= now) {
      await deliverMeetingLetters(ctx, visit.couple_id, member.user_id, visitLettersWrittenBefore(visit, at));
    }
  }
}

/**
 * Sends the letter `p_letter_id` to the caller's partner. The phone picks the id, so a send and
 * its retries are the same write. `p_delivery_kind` is `now`, `at` (with `p_deliver_at`, at most a
 * year ahead), `morning` (the partner's next 08:00) or `together` (the next meeting). The letter
 * stays sealed until then, and `deliver_letter` runs at that time. A letter for the next meeting
 * arrives when the caller's phone shows the partners together (`location.ts`), or at 20:00 on the
 * partner's clock on the first day of a planned visit (`sweep_letters_for_visits`). It fails with
 * `55000` when the composer would not offer it now (`offersMeetingLetter`). An `open_when` letter
 * shows its envelope at once and stays sealed until the partner opens it, and fails with `55000`
 * while the partner's app is too old to show it, and with `54000` while
 * `MAX_LETTERS_FOR_LATER` of them wait. `p_goodbye` marks an `at` letter that was hidden during a
 * visit, which arrives after `p_deliver_at` when the visit lasts longer than its author's phone
 * knew (`goodbyeLetterTime`). The optional image is a
 * `letter_image` upload reserved for this letter. Returns the letter as its author sees it now, or
 * null when the author deleted it since.
 */
export const send_letter = readerMutation("letters:send_letter", {
  args: letterWriteArgs,
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const { coupleId, letterId, assetId, nowMs, delivery, goodbye: sent, content, input } = await letterWrite(ctx, userId, "send", args);
    await runClientOperation(ctx, userId, input, async () => {
      await consumeRateLimit(ctx, "letterSend", userId);
      await assertNoPendingAccountDeletion(ctx, userId);

      const existing = await getByUuid(ctx, "letters", letterId);
      if (existing) {
        if (existing.couple_id !== coupleId || existing.author_user_id !== userId) {
          return fail("42501", "letter belongs to someone else");
        }
        return null;
      }
      const recipientId = (await partnerOf(ctx, coupleId, userId)) ?? fail("42501", "a letter needs a partner to receive it");
      if (delivery.kind === "together" && !offersMeetingLetter(await meetingOptions(ctx, coupleId, recipientId, new Date(nowMs).toISOString()))) {
        return fail("55000", "a letter for the next meeting needs a visit ahead or both sharing location, while apart");
      }
      if (delivery.kind === "open_when") await assertTakesOneForLater(ctx, coupleId, recipientId);

      if (assetId !== undefined) await assertLetterImage(ctx, assetId, userId, coupleId, letterId);

      const { deliverAt, goodbye } = await deliveryAfterSave(
        ctx, coupleId, delivery, deliverAtFor(delivery, nowMs, await morningLetterTimeZone(ctx, coupleId, recipientId)), sent,
      );
      const sentAt = nowIso();
      const docId = await ctx.db.insert("letters", {
        id: letterId,
        couple_id: coupleId,
        author_user_id: userId,
        recipient_user_id: recipientId,
        ...content,
        media_asset_id: assetId,
        delivery_kind: delivery.kind,
        deliver_at: deliverAt ?? undefined,
        goodbye,
        waits_since: sentAt,
        state: "sealed",
        moderation_status: "visible",
        created_at: sentAt,
      });
      if (delivery.kind === "open_when") await ctx.scheduler.runAfter(0, internal.letters.notify_letter_arrived, { letter_id: letterId });
      if (deliverAt === null) return null;
      if (Date.parse(deliverAt) <= nowMs) {
        await deliverLetter(ctx, (await ctx.db.get(docId))!);
      } else {
        await scheduleDelivery(ctx, (await ctx.db.get(docId))!, deliverAt);
      }
      return null;
    });
    // Read after the operation, so a replay returns the letter as it is now.
    const letter = await getByUuid(ctx, "letters", letterId);
    return letter && letter.couple_id === coupleId ? letterForViewer(letter, await letterViewer(ctx, coupleId, userId, args)) : null;
  },
});

/** Schedules `deliver_letter` for `deliverAt` and keeps the job's id on the letter, so an edit can cancel it. */
async function scheduleDelivery(ctx: WriterCtx, letter: Doc<"letters">, deliverAt: string): Promise<void> {
  const jobId = await ctx.scheduler.runAt(Date.parse(deliverAt), internal.letters.deliver_letter, { letter_id: letter.id });
  await ctx.db.patch(letter._id, { delivery_job_id: jobId });
}

/**
 * Cancels the letter's scheduled delivery while it still waits. Without this, every edit of the
 * time would leave one more job behind, each up to a year out.
 */
async function cancelDelivery(ctx: WriterCtx, letter: Doc<"letters">): Promise<void> {
  if (letter.delivery_job_id === undefined) return;
  const job = await ctx.db.system.get(letter.delivery_job_id);
  if (job?.state.kind === "pending") await ctx.scheduler.cancel(letter.delivery_job_id);
  await ctx.db.patch(letter._id, { delivery_job_id: undefined });
}

/**
 * Delivers the letter `letter_id` at its time. Runs from the scheduler that `send_letter` or
 * `edit_letter` set. A letter that was deleted, already delivered, or whose couple ended stays as
 * it is, and so does one whose time an edit moved later, which the job for its new time delivers.
 */
export const deliver_letter = internalMutation({
  args: { letter_id: v.string() },
  handler: async (ctx, args) => {
    const letter = await getByUuid(ctx, "letters", args.letter_id);
    if (letter?.deliver_at !== undefined && Date.parse(letter.deliver_at) <= Date.now()) {
      await deliverLetter(ctx, letter);
    }
    return null;
  },
});

/**
 * Moves the couple's hidden letters that wait for a visit that now ends later. `save_visit` starts
 * it after every change of a visit's days, whether or not there is such a letter, so nothing about
 * the save tells the partner that one exists. A letter this run doesn't reach is moved when its
 * time comes (`deliverLetter`).
 */
export const follow_visits = internalMutation({
  args: { couple_id: v.string() },
  handler: async (ctx, args) => {
    const hidden = await ctx.db
      .query("letters")
      .withIndex("by_couple_id_state_deleted_at_goodbye_last_day", (q) =>
        q.eq("couple_id", args.couple_id).eq("state", "sealed").eq("deleted_at", undefined).gte("goodbye.last_day", ""))
      .take(DUE_LETTER_PAGE);
    for (const letter of hidden) await moveAfterVisit(ctx, letter);
    return null;
  },
});

/** The next page of `deliverMeetingLetters`. */
export const deliver_meeting_letters = internalMutation({
  args: { couple_id: v.string(), recipient_user_id: v.string(), written_before: v.optional(v.string()) },
  handler: async (ctx, args) => {
    await deliverMeetingLetters(ctx, args.couple_id, args.recipient_user_id, args.written_before);
    return null;
  },
});

/**
 * Changes the sealed letter `p_letter_id` that the caller wrote. It takes the card, the note, the
 * image and the delivery as `send_letter` does, and replaces all of them, so the last change saved
 * wins. The partner can tell nothing until the letter arrives: a sealed letter is outside every
 * range they read. Only the envelope of an `open_when` letter shows before, so they see its text
 * change, and see it go when the letter gets another delivery. A replaced or removed image is queued for deletion. Moving a letter to the next
 * meeting needs what `send_letter` needs (`55000` otherwise), and it then waits from now, so a visit
 * whose evening has passed does not bring it on. A change that keeps "in the morning" keeps the
 * morning it was set for, so it arrives at once when that morning came before its job ran. A hidden
 * letter still waits for the end of its visit, also when an app that doesn't send `p_goodbye` gives
 * it a new time. A letter that arrived fails with `40001`, a
 * deleted or missing one with `P0002`, and someone else's with `42501`. Returns the letter as its
 * author sees it now, also on a replay after it arrived.
 */
export const edit_letter = readerMutation("letters:edit_letter", {
  args: letterWriteArgs,
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const { coupleId, letterId, assetId, nowMs, delivery, goodbye: sent, content, input } = await letterWrite(ctx, userId, "edit", args);
    await runClientOperation(ctx, userId, input, async () => {
      await consumeRateLimit(ctx, "letterEdit", userId);
      const letter = await getByUuid(ctx, "letters", letterId);
      if (letter && (letter.couple_id !== coupleId || letter.author_user_id !== userId)) {
        return fail("42501", "only the author can change a letter");
      }
      if (!letter || letter.deleted_at !== undefined) return fail("P0002", "letter was deleted");
      if (letter.state !== "sealed") return fail("40001", "letter already arrived");
      const startsWaiting = delivery.kind === "together" && letter.delivery_kind !== "together";
      const now = new Date(nowMs).toISOString();
      if (startsWaiting && !offersMeetingLetter(await meetingOptions(ctx, coupleId, letter.recipient_user_id, now))) {
        return fail("55000", "a letter for the next meeting needs a visit ahead or both sharing location, while apart");
      }
      const showsEnvelope = delivery.kind === "open_when" && letter.delivery_kind !== "open_when";
      if (showsEnvelope) await assertTakesOneForLater(ctx, coupleId, letter.recipient_user_id);
      if (assetId !== undefined) {
        await assertLetterImage(ctx, assetId, userId, coupleId, letterId);
      }

      // A change that keeps "in the morning" keeps the morning it was set for, also once it came.
      const asked = delivery.kind === "morning" && letter.delivery_kind === "morning" && letter.deliver_at
        ? letter.deliver_at
        : deliverAtFor(delivery, nowMs, await morningLetterTimeZone(ctx, coupleId, letter.recipient_user_id));
      const { deliverAt, goodbye } = await deliveryAfterSave(ctx, coupleId, delivery, asked, sent, letter);
      await ctx.db.patch(letter._id, {
        ...content,
        media_asset_id: assetId,
        delivery_kind: delivery.kind,
        deliver_at: deliverAt ?? undefined,
        goodbye,
        waits_since: startsWaiting ? now : letter.waits_since,
      });
      if (letter.media_asset_id !== assetId) await queueOrphanedMediaAssetForDelete(ctx, letter.media_asset_id);
      if (deliverAt !== letter.deliver_at) await cancelDelivery(ctx, letter);
      if (showsEnvelope) await ctx.scheduler.runAfter(0, internal.letters.notify_letter_arrived, { letter_id: letterId });
      // A letter for the next meeting or a moment has no time. The meeting paths read only `together` letters.
      if (deliverAt === null) return null;
      if (Date.parse(deliverAt) <= nowMs) {
        await deliverLetter(ctx, (await ctx.db.get(letter._id))!);
      } else if (deliverAt !== letter.deliver_at) {
        await scheduleDelivery(ctx, (await ctx.db.get(letter._id))!, deliverAt);
      }
      return null;
    });
    const letter = await getByUuid(ctx, "letters", letterId);
    return letter && letter.couple_id === coupleId ? letterForViewer(letter, await letterViewer(ctx, coupleId, userId, args)) : null;
  },
});

/**
 * The `deliver-due-letters` sweep. Delivers every sealed letter whose time has come, in pages, so
 * a letter arrives even when its scheduled `deliver_letter` was lost. A restore from a backup
 * carries no scheduled jobs, a renamed function leaves its old jobs pointing nowhere, and a failed
 * job is not retried. A letter waiting for a couple that ended stays in the range and writes
 * nothing until the relationship cleanup deletes it. A run starts `sweep_letters_for_visits` only
 * when it has a visit to read, since most of the 288 runs a day have none.
 */
export const deliver_due_letters = internalMutation({
  args: {
    p_now: v.optional(v.union(v.null(), v.string())),
    cursor: v.optional(v.union(v.null(), v.string())),
  },
  handler: async (ctx, args) => {
    const now = optionalTimestampArg(args.p_now) ?? nowIso();
    const page = await ctx.db
      .query("letters")
      .withIndex("by_state_deleted_at_deliver_at", (q) =>
        q.eq("state", "sealed").eq("deleted_at", undefined).gte("deliver_at", "").lte("deliver_at", now))
      .paginate({ numItems: DUE_LETTER_PAGE, cursor: args.cursor ?? null });
    for (const letter of page.page) await deliverLetter(ctx, letter);
    if (!page.isDone) {
      await ctx.scheduler.runAfter(0, internal.letters.deliver_due_letters, { p_now: now, cursor: page.continueCursor });
    }
    const isFirstPage = args.cursor === undefined || args.cursor === null;
    if (isFirstPage && await visitsToSweep(ctx, now).first()) {
      await ctx.scheduler.runAfter(0, internal.letters.sweep_letters_for_visits, { p_now: now });
    }
    return null;
  },
});

/**
 * The visits whose evening may have come at `now`: the first day is from `VISIT_SWEEP_DAYS` days
 * before today in UTC to today, since an evening on a later first day has not come in any zone.
 */
function visitsToSweep(ctx: ReaderCtx, now: string) {
  const today = now.slice(0, 10);
  return ctx.db
    .query("visits")
    .withIndex("by_deleted_at_start_date", (q) =>
      q.eq("deleted_at", undefined).gte("start_date", addDaysToDate(today, -VISIT_SWEEP_DAYS)).lte("start_date", today));
}

/**
 * The visit half of the delivery sweep, every 5 minutes while `visitsToSweep` has any. Pages over
 * them and delivers what each has brought on (`deliverVisitLetters`).
 * Nothing is scheduled per visit or letter, so a moved or deleted visit, a recipient in a new zone
 * or an ended couple needs nothing undone. A run that never happened is made up by the next for
 * at least two days after the evening.
 */
export const sweep_letters_for_visits = internalMutation({
  args: {
    p_now: v.optional(v.union(v.null(), v.string())),
    cursor: v.optional(v.union(v.null(), v.string())),
  },
  handler: async (ctx, args) => {
    const now = optionalTimestampArg(args.p_now) ?? nowIso();
    const page = await visitsToSweep(ctx, now)
      .paginate({ numItems: DUE_LETTER_PAGE, cursor: args.cursor ?? null });
    for (const visit of page.page) await deliverVisitLetters(ctx, visit, now);
    if (!page.isDone) {
      await ctx.scheduler.runAfter(0, internal.letters.sweep_letters_for_visits, { p_now: now, cursor: page.continueCursor });
    }
    return null;
  },
});

/**
 * Tells the recipient that the letter `letter_id` arrived, or that the envelope of an `open_when`
 * letter did, unless it was deleted or opened or the couple ended since.
 */
export const notify_letter_arrived = internalMutation({
  args: { letter_id: v.string() },
  handler: async (ctx, args) => {
    const letter = await getByUuid(ctx, "letters", args.letter_id);
    const showsEnvelope = letter?.state === "sealed" && letter.delivery_kind === "open_when";
    if (!letter || letter.deleted_at !== undefined || !(showsEnvelope || letter.state === "delivered") ||
        !(await bothStillTogether(ctx, letter))) {
      return null;
    }
    await enqueueLetterNotification(ctx, letter, "letter_arrived");
    return null;
  },
});

/**
 * Opens the letter `p_letter_id` that the caller received, and tells its author. Opening it again
 * changes nothing. Returns the whole letter. A letter its author deleted fails with `P0002`. A
 * sealed, hidden or someone else's letter fails with `42501`. An `open_when` letter arrives by
 * being opened, and only an app that asks with `p_open_when` can do that.
 */
export const open_letter = readerMutation("letters:open_letter", {
  args: { p_letter_id: v.string(), ...openWhenArg },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const letterId = uuidArg(args.p_letter_id);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const letter = await getByUuid(ctx, "letters", letterId);
    if (letter && (letter.couple_id !== coupleId || letter.recipient_user_id !== userId)) {
      return fail("42501", "letter is not available");
    }
    if (!letter || letter.deleted_at !== undefined) return fail("P0002", "letter was deleted");
    const viewer = await letterViewer(ctx, coupleId, userId, args);
    if (letterForViewer(letter, viewer) === null) return fail("42501", "letter is not available");
    // The recipient sees a sealed letter only when it is an `open_when` one.
    const arrives = letter.state === "sealed";
    const state = nextLetterState(letter.state, arrives ? "open_when" : "open");
    if (state === null) return letterForViewer(letter, viewer);
    const now = nowIso();
    const opened = { ...letter, state, opened_at: now, ...(arrives ? { delivered_at: now } : {}) };
    await ctx.db.patch(letter._id, { state, opened_at: now, delivered_at: opened.delivered_at });
    await enqueueLetterNotification(ctx, opened, "letter_opened");
    return letterForViewer(opened, viewer);
  },
});

/**
 * Deletes the letter `p_letter_id` for both partners. Only its author may, and someone else's
 * letter fails with `42501` even when it is already deleted. A sealed letter is unsent, so it never
 * arrives. The row stays as a tombstone without its card, words or image, and the image is queued
 * for deletion. A report keeps what it showed in its snapshot. A missing or already deleted letter
 * of the caller's is fine. It needs no subscription.
 *
 * `p_unsend` says the author was told that the partner never gets the letter, so it fails with
 * `40001` once the letter arrived. Apps before 1.0.2 don't send it. There a delete of an arrived
 * letter looks the same whether the author meant to unsend it or to delete it for both.
 */
export const delete_letter = mutation({
  args: { p_letter_id: v.string(), p_unsend: v.optional(v.boolean()), ...clientOperationArgs },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const letterId = uuidArg(args.p_letter_id);
    const coupleId = await getCoupleIdForOwnRemoval(ctx, userId);

    const input = toClientOperation(args, {
      kind: "delete_letter",
      scope: `letter:${letterId}`,
      request: { kind: "delete_letter", couple_id: coupleId, id: letterId, ...(args.p_unsend ? { unsend: true } : {}) },
    });
    await runClientOperation(ctx, userId, input, async () => {
      const existing = await getByUuid(ctx, "letters", letterId);
      if (existing && (existing.couple_id !== coupleId || existing.author_user_id !== userId)) {
        return fail("42501", "only the author can delete a letter");
      }
      if (!existing || existing.deleted_at !== undefined) return null;
      if (args.p_unsend && existing.state !== "sealed") return fail("40001", "letter already arrived");
      await cancelDelivery(ctx, existing);
      await ctx.db.patch(existing._id, {
        deleted_at: nowIso(), sealed_template: undefined,
        body: undefined, occasion: undefined, content_revision: undefined, media_asset_id: undefined,
        goodbye: undefined,
      });
      // After the patch above, so the image no longer counts as shown by this letter.
      await queueOrphanedMediaAssetForDelete(ctx, existing.media_asset_id);
      return null;
    });
    return null;
  },
});
