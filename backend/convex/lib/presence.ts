import { Presence } from "@convex-dev/presence";
import { components } from "../_generated/api";
import type { Doc } from "../_generated/dataModel";
import type { ReaderCtx, WriterCtx } from "./db";
import type { GameKind } from "./games";
import { consumeRateLimit } from "./rateLimits";
import type { ChatPlace } from "./threadSubjects";
import { GAME_KINDS } from "./validators";

// Who has the app open, who has a game screen open, which memory photo they look at, who has a
// chat open and who is typing in it, and who has unsent work on a daily question, kept by the
// @convex-dev/presence component. The component marks a user offline on its
// own once heartbeats stop, so no cron and no clock read in a query decides it.
//
// Only server code calls the component. The caller checks couple access first and passes
// a room built here from the couple id, so a client never names a room or a user. Every
// room id starts with the couple id, which is how relationship cleanup finds them.

const presence = new Presence(components.presence);

/** The open game screen of either partner, one room per couple and game. */
export function gameRoom(coupleId: string, kind: GameKind): string {
  return `${gameRoomPrefix(coupleId)}${kind}`;
}

const gameRoomPrefix = (coupleId: string) => `${coupleId}:game:`;

/** The app open and in front on either partner's phone, one room per couple. */
export function appRoom(coupleId: string): string {
  return `${coupleId}:app`;
}

/** The couple's widget drawing screen open on either partner's phone, one room per couple. */
export function drawingRoom(coupleId: string): string {
  return `${coupleId}:drawing`;
}

/** A photo of a memory, by the memory's id and the photo's media asset id. */
export type MemoryPhotoPlace = { memory_id: string; media_id: string };

/** A memory's photo on screen on either partner's phone, one room per couple, memory and photo. */
export function memoryPhotoRoom(coupleId: string, photo: MemoryPhotoPlace): string {
  return `${memoryPhotoRoomPrefix(coupleId)}${photo.memory_id}:${photo.media_id}`;
}

const memoryPhotoRoomPrefix = (coupleId: string) => `${coupleId}:memory-photo:`;

function memoryPhotoOfRoomKey(key: string): MemoryPhotoPlace | null {
  const [memoryId, mediaId, ...rest] = key.split(":");
  return memoryId && mediaId && rest.length === 0 ? { memory_id: memoryId, media_id: mediaId } : null;
}

/** Unsent work on one daily question on a partner's phone, one room per couple and question instance. */
export function dailyDraftRoom(coupleId: string, instanceId: string): string {
  return `${coupleId}:daily-draft:${instanceId}`;
}

/** Typing in one chat, named by its place, so a reader can tell which chat it is. */
export function chatTypingRoom(coupleId: string, place: ChatPlace): string {
  return `${typingRoomPrefix(coupleId)}${chatRoomKey(place)}`;
}

/** An open chat screen, named like its typing room. */
export function chatOpenRoom(coupleId: string, place: ChatPlace): string {
  return `${chatRoomPrefix(coupleId)}${chatRoomKey(place)}`;
}

const typingRoomPrefix = (coupleId: string) => `${coupleId}:typing:`;
const chatRoomPrefix = (coupleId: string) => `${coupleId}:chat:`;

/** The chat's kind, then its game or its subject's id. `chatPlaceOfRoomKey` reads it back. */
function chatRoomKey(place: ChatPlace): string {
  switch (place.kind) {
    case "couple":
      return "couple";
    case "game":
      return `game:${place.game_kind}`;
    case "daily_question":
      return `daily_question:${place.daily_question_id}`;
    case "memory":
      return `memory:${place.memory_id}`;
    case "story":
      return `story:${place.story_id}`;
  }
}

function chatPlaceOfRoomKey(key: string): ChatPlace | null {
  if (key === "couple") return { kind: "couple" };
  const separator = key.indexOf(":");
  if (separator < 0) return null;
  const id = key.slice(separator + 1);
  switch (key.slice(0, separator)) {
    case "game": {
      const game = GAME_KINDS.find((kind) => kind === id);
      return game === undefined ? null : { kind: "game", game_kind: game };
    }
    case "daily_question":
      return { kind: "daily_question", daily_question_id: id };
    case "memory":
      return { kind: "memory", memory_id: id };
    case "story":
      return { kind: "story", story_id: id };
    default:
      return null;
  }
}

/**
 * A heartbeat (`present` true) or leaving the room (`present` false). Each user has one
 * session per room, so leaving from one phone clears the user in that room. Without another
 * heartbeat the component marks the user offline `timeoutMs` after this one. Returns whether the
 * user was in the room before.
 *
 * Only a join or a leave changes what the partner's presence queries read. A join takes from
 * `presenceJoin`, so a phone that flips in and out cannot rerun them without end. A heartbeat that
 * keeps the user in the room and a leave are free, and a leave of a user who is not in the room
 * writes nothing.
 *
 * A caller that has already read who is online passes `wasPresent`, which saves reading the room.
 */
export async function setPresent(
  ctx: WriterCtx,
  roomId: string,
  userId: string,
  present: boolean,
  timeoutMs: number,
  wasPresent?: boolean,
): Promise<boolean> {
  wasPresent ??= (await onlineUserIds(ctx, roomId)).includes(userId);
  if (present) {
    if (!wasPresent) await consumeRateLimit(ctx, "presenceJoin", userId);
    // The component times a session out 2.5 heartbeat intervals after the last heartbeat.
    await presence.heartbeat(ctx, roomId, userId, `${roomId}:${userId}`, timeoutMs / 2.5);
  } else if (wasPresent) {
    await presence.removeRoomUser(ctx, roomId, userId);
  }
  return wasPresent;
}

/** Deletes the time the user went offline from the room. A user who is online stays. */
export async function forgetOfflineRoomUser(ctx: WriterCtx, roomId: string, userId: string): Promise<void> {
  const rows = await presence.listRoom(ctx, roomId, false);
  if (rows.some((row) => row.userId === userId && !row.online)) await presence.removeRoomUser(ctx, roomId, userId);
}

/** "Show when I'm here". Missing means shown. */
export const showsPresence = (profile: Doc<"profiles"> | null) => profile?.shows_presence !== false;

/**
 * Whether the user has the app open in the couple's app room, and otherwise when they last left
 * it: `leftAppAt` when they said so (`member_status.left_app_at`), or the time the component marked
 * them offline after their heartbeats stopped, whichever is newer. Reads no clock.
 */
export async function lastInApp(
  ctx: ReaderCtx,
  coupleId: string,
  userId: string,
  leftAppAt: string | undefined,
): Promise<{ in_app: boolean; last_in_app_at: string | null }> {
  const row = (await presence.listRoom(ctx, appRoom(coupleId), false)).find((member) => member.userId === userId);
  if (row?.online) return { in_app: true, last_in_app_at: null };
  const timedOutAt = row && row.lastDisconnected > 0 ? new Date(row.lastDisconnected).toISOString() : undefined;
  const newest = [leftAppAt, timedOutAt].filter((time) => time !== undefined).sort().at(-1);
  return { in_app: false, last_in_app_at: newest ?? null };
}

/** The users online in a room. Reads no clock, so queries may call it. */
export async function onlineUserIds(ctx: ReaderCtx, roomId: string): Promise<string[]> {
  return (await presence.listRoom(ctx, roomId, true)).map((row) => row.userId);
}

/** The ids of the rooms the user is online in, across all their couples. Reads no clock. */
export async function onlineRoomIds(ctx: ReaderCtx, userId: string): Promise<string[]> {
  return (await presence.listUser(ctx, userId, true, 1000)).map((row) => row.roomId);
}

/**
 * Puts the user in the room of the memory photo they look at, and takes them out of the couple's
 * other memory photo rooms, so the partner reads one photo. Null takes them out of all of them.
 * `onlineRooms` is the user's `onlineRoomIds`, read in the same mutation.
 */
export async function setMemoryPhoto(
  ctx: WriterCtx,
  coupleId: string,
  userId: string,
  photo: MemoryPhotoPlace | null,
  timeoutMs: number,
  onlineRooms: string[],
): Promise<void> {
  const prefix = memoryPhotoRoomPrefix(coupleId);
  const current = photo === null ? null : memoryPhotoRoom(coupleId, photo);
  for (const roomId of onlineRooms) {
    if (roomId.startsWith(prefix) && roomId !== current) await presence.removeRoomUser(ctx, roomId, userId);
  }
  if (current !== null) await setPresent(ctx, current, userId, true, timeoutMs, onlineRooms.includes(current));
}

/** True while the user has the game screen open. */
export async function isGamePresent(ctx: ReaderCtx, coupleId: string, kind: GameKind, userId: string): Promise<boolean> {
  return (await onlineUserIds(ctx, gameRoom(coupleId, kind))).includes(userId);
}

/**
 * Who has each of these games open in the couple, from each game's own room. A query that calls it reruns
 * when a game screen opens or closes, and not when either partner joins or leaves another room,
 * such as a chat's typing room, as it would with `openGameKinds`.
 */
export async function gameRoomUsers(ctx: ReaderCtx, coupleId: string, kinds: GameKind[]): Promise<Map<GameKind, string[]>> {
  const entries = await Promise.all(
    kinds.map(async (kind) => [kind, await onlineUserIds(ctx, gameRoom(coupleId, kind))] as const),
  );
  return new Map(entries);
}

/** The game kinds a user has open in a couple's rooms. One read for all kinds, where `onlineUserIds` reads one room. */
export async function openGameKinds(ctx: ReaderCtx, coupleId: string, userId: string): Promise<Set<string>> {
  const prefix = gameRoomPrefix(coupleId);
  const rooms = await presence.listUser(ctx, userId, true, 1000);
  return new Set(rooms.filter(({ roomId }) => roomId.startsWith(prefix)).map(({ roomId }) => roomId.slice(prefix.length)));
}

/**
 * Where a partner is in the app: the game screens they have open, whether they have the drawing
 * open, the memory photo they look at, a chat screen and the chat they type in.
 */
export type PartnerPlaces = {
  games: GameKind[];
  drawing: boolean;
  memory_photo: MemoryPhotoPlace | null;
  chat: ChatPlace | null;
  typing: ChatPlace | null;
};

/**
 * Where the user is in the couple's rooms, from one read of their online rooms, or null while
 * they are not in the app room. Open games come in `GAME_KINDS` order, and the app keeps the
 * order they opened in. Several open chats, or memory photos, name the first room id, so every read
 * picks the same one.
 */
export async function placesInApp(ctx: ReaderCtx, coupleId: string, userId: string): Promise<PartnerPlaces | null> {
  const prefix = `${coupleId}:`;
  const rooms = (await presence.listUser(ctx, userId, true, 1000))
    .map(({ roomId }) => roomId)
    .filter((roomId) => roomId.startsWith(prefix))
    .sort();
  if (!rooms.includes(appRoom(coupleId))) return null;
  const keysAfter = (roomPrefix: string) =>
    rooms.filter((roomId) => roomId.startsWith(roomPrefix)).map((roomId) => roomId.slice(roomPrefix.length));
  const firstPlace = (keys: string[]) => keys.map(chatPlaceOfRoomKey).find((place) => place !== null) ?? null;
  const games = new Set(keysAfter(gameRoomPrefix(coupleId)));
  return {
    games: GAME_KINDS.filter((kind) => games.has(kind)),
    drawing: rooms.includes(drawingRoom(coupleId)),
    memory_photo:
      keysAfter(memoryPhotoRoomPrefix(coupleId)).map(memoryPhotoOfRoomKey).find((place) => place !== null) ?? null,
    chat: firstPlace(keysAfter(chatRoomPrefix(coupleId))),
    typing: firstPlace(keysAfter(typingRoomPrefix(coupleId))),
  };
}

/**
 * Removes every presence room these users are in whose id starts with `prefix`, for all
 * members of the room. Pass a couple id when the relationship ends, or "" to clear everything
 * of a deleted account.
 */
export async function removePresenceRooms(ctx: WriterCtx, userIds: string[], prefix: string, page = 1000): Promise<void> {
  for (const userId of userIds) {
    let limit = page;
    while (true) {
      const rooms = await presence.listUser(ctx, userId, false, limit);
      const matching = rooms.filter(({ roomId }) => roomId.startsWith(prefix));
      for (const { roomId } of matching) await presence.removeRoom(ctx, roomId);
      if (rooms.length < limit) break;
      // The component has no cursor. Grow past unrelated rooms without removing them.
      if (matching.length === 0) limit += page;
    }
  }
}

/**
 * Removes the rooms other than the app room where the user went offline before `before` (ms) and
 * nobody is online. Chat, typing and memory photo rooms carry the id of the memory, story or
 * question, so without this a row of every chat or photo the user ever opened stays. Readers ask
 * only who is online, and the next heartbeat makes the room again.
 */
export async function removeOfflineRooms(ctx: WriterCtx, userId: string, before: number): Promise<void> {
  for (const row of await presence.listUser(ctx, userId, false, 1000)) {
    if (row.online || row.lastDisconnected >= before || row.roomId.endsWith(":app")) continue;
    if ((await presence.listRoom(ctx, row.roomId, true)).length > 0) continue;
    await presence.removeRoom(ctx, row.roomId);
  }
}
