import { readerMutation } from "./lib/protectedReader";
import { v } from "convex/values";
import { internal } from "./_generated/api";
import { query } from "./_generated/server";
import { mutation } from "./lib/functions";
import { getCurrentEntitledCoupleId, listActiveMembers } from "./lib/access";
import { assertNoPendingAccountDeletion } from "./lib/accountDeletion";
import { requireUserId } from "./lib/auth";
import type { ReaderCtx, WriterCtx } from "./lib/db";
import { fail } from "./lib/errors";
import { uuidArg } from "./lib/ids";
import { signLiveTicket } from "./lib/liveTicket";
import { clearMemberStatusPart, findMemberStatus, writeMemberStatus } from "./lib/memberStatus";
import {
  appRoom,
  drawingRoom,
  forgetOfflineRoomUser,
  type MemoryPhotoPlace,
  onlineRoomIds,
  placesInApp,
  setMemoryPhoto,
  setPresent,
  showsPresence,
} from "./lib/presence";
import { nowIso } from "./lib/time";
import { findProfile, updateProfile } from "./lib/profiles";
import { consumeRateLimit } from "./lib/rateLimits";

// Whether the partner has Paeonia open, and where in it they are: a game, the drawing, a memory's
// photo, a chat, or typing in one. The app shows it as the partner's floating avatar. Each person can turn it off,
// and then neither partner sees the other, so nobody watches someone who cannot watch back.

/**
 * The app room ends this long after the last heartbeat, such as when the app was killed. The app
 * sends one every 12 seconds while it is in front and says when it leaves.
 */
const APP_PRESENCE_TIMEOUT_MS = 30_000;

/**
 * The app room, the drawing room while `drawing`, and the room of `memoryPhoto`. Leaving leaves
 * them all. Returns whether the user was in the app room before. Every open phone calls this every
 * 12 seconds, so one read of the user's online rooms answers for all of them.
 */
async function setInApp(
  ctx: WriterCtx,
  coupleId: string,
  userId: string,
  present: boolean,
  drawing = false,
  memoryPhoto: MemoryPhotoPlace | null = null,
) {
  const inApp = appRoom(coupleId);
  const inDrawing = drawingRoom(coupleId);
  const rooms = await onlineRoomIds(ctx, userId);
  const wasInApp = rooms.includes(inApp);
  await setPresent(ctx, inApp, userId, present, APP_PRESENCE_TIMEOUT_MS, wasInApp);
  await setPresent(ctx, inDrawing, userId, present && drawing, APP_PRESENCE_TIMEOUT_MS, rooms.includes(inDrawing));
  await setMemoryPhoto(ctx, coupleId, userId, present ? memoryPhoto : null, APP_PRESENCE_TIMEOUT_MS, rooms);
  return wasInApp;
}

/**
 * A heartbeat while the app is in front (`p_present` true), or leaving (false). `p_drawing` says
 * the drawing screen is open, and `p_memory_photo` the memory photo on screen. The app sends a
 * heartbeat as either changes. A person who
 * hides their presence leaves the rooms instead, so a heartbeat from a phone that has not heard of
 * the change yet shows nothing. Returns null.
 */
export const set_app_presence = mutation({
  args: {
    p_present: v.boolean(),
    p_drawing: v.boolean(),
    p_memory_photo: v.union(v.null(), v.object({ memory_id: v.string(), media_id: v.string() })),
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    await assertNoPendingAccountDeletion(ctx, userId);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const shows = showsPresence(await findProfile(ctx, userId));
    const present = args.p_present && shows;
    const memoryPhoto = args.p_memory_photo && {
      memory_id: uuidArg(args.p_memory_photo.memory_id),
      media_id: uuidArg(args.p_memory_photo.media_id),
    };
    const wasInApp = await setInApp(ctx, coupleId, userId, present, args.p_drawing, memoryPhoto);
    // The partner sees when this person was last here (`get_partner_status`). Coming back deletes the
    // last time, so only the latest is kept, here or in the presence component after a timeout.
    if (present && !wasInApp) {
      await clearMemberStatusPart(ctx, coupleId, userId, "left_app_at");
    } else if (!present && wasInApp && shows) {
      const existing = await findMemberStatus(ctx, coupleId, userId);
      await writeMemberStatus(ctx, coupleId, userId, existing, { left_app_at: nowIso() });
    }
    return null;
  },
});

/** Whether the caller shows their presence, and the partner with their own setting. */
async function presenceSettings(ctx: ReaderCtx, coupleId: string, userId: string) {
  const shows = showsPresence(await findProfile(ctx, userId));
  const partnerId = (await listActiveMembers(ctx, coupleId)).find((member) => member.user_id !== userId)?.user_id;
  const partner = partnerId === undefined ? null : { id: partnerId, shows: showsPresence(await findProfile(ctx, partnerId)) };
  return { shows, partner };
}

/**
 * Turns "Show when I'm here" on or off. Off takes the caller out of the app rooms at once. Either
 * change deletes when each of the two last left the app, so nobody sees a time from while one of
 * them could not see the other's, and closes the couple's presence room on the relay, so its sockets
 * reconnect with a ticket that checks the setting again.
 */
export const set_shows_presence = mutation({
  args: { p_shows: v.boolean() },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    await assertNoPendingAccountDeletion(ctx, userId);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const profile = await findProfile(ctx, userId);
    if (!profile || profile.deleted_at !== undefined) {
      return fail("P0002", "active profile was not found");
    }
    if (!args.p_shows) await setInApp(ctx, coupleId, userId, false);
    if (showsPresence(profile) !== args.p_shows) {
      await updateProfile(ctx, profile, { shows_presence: args.p_shows });
      for (const member of await listActiveMembers(ctx, coupleId)) {
        await forgetOfflineRoomUser(ctx, appRoom(coupleId), member.user_id);
        await clearMemberStatusPart(ctx, coupleId, member.user_id, "left_app_at");
      }
      await ctx.scheduler.runAfter(0, internal.liveRelay.revoke_presence, { couple_id: coupleId });
    }
    return { shows_presence: args.p_shows };
  },
});

/**
 * The caller's own setting, the partner's (`partner_shows_presence`, false without a partner), and
 * where the partner is while they have the app open. `partner` is null unless both partners show
 * their presence and the partner is in the app room. Its `games` are the game screens they have
 * open, `drawing` whether the drawing is open and `memory_photo` the memory photo they look at.
 * `chat` is the chat screen they have open and `typing` the chat they type in, each a `ChatPlace`.
 * It reads no clock. The presence component ends each room after its timeout, which updates this query.
 */
export const get_partner_presence = query({
  args: {},
  handler: async (ctx) => {
    const userId = await requireUserId(ctx);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const { shows, partner } = await presenceSettings(ctx, coupleId, userId);
    return {
      shows_presence: shows,
      partner_shows_presence: partner?.shows ?? false,
      partner: shows && partner?.shows ? await placesInApp(ctx, coupleId, partner.id) : null,
    };
  },
});

/**
 * A 60-second ticket for the couple's presence room on the relay (`<couple>:presence`), which tells
 * the partner at once when this phone comes to Paeonia, leaves it or moves between screens. Null
 * while either partner hides their presence, or while the relay is not configured.
 */
export const create_presence_live_ticket = readerMutation("appPresence:create_presence_live_ticket", {
  args: {},
  handler: async (ctx) => {
    const userId = await requireUserId(ctx);
    await assertNoPendingAccountDeletion(ctx, userId);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    await consumeRateLimit(ctx, "liveTicket", userId);
    const { shows, partner } = await presenceSettings(ctx, coupleId, userId);
    if (!shows || !partner?.shows) return null;
    return await signLiveTicket(ctx, { coupleId, userId, channel: "presence" });
  },
});
