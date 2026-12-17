import enOpenings from "../../games/story-chain/openings/en.json";
import nbOpenings from "../../games/story-chain/openings/nb.json";
import enWords from "../../games/story-chain/words/en.json";
import nbWords from "../../games/story-chain/words/nb.json";
import type { Doc } from "../_generated/dataModel";
import { canAccessCoupleContent, listActiveMembers } from "./access";
import type { ReaderCtx, WriterCtx } from "./db";
import { getByUuid } from "./db";
import { currentEncryptionEpoch } from "./encryption";
import type { GameBackend } from "./gameRegistry";
import { enqueueGamePush, remindEachTurn, TURN_REMINDER_AFTER_MS } from "./games";
import type { GameLanguage } from "./gameWords";
import { addMs, nowIso } from "./time";

export type StoryOpening = { id: string; text: string };
export type StoryWord = { id: string; text: string };

/** The writer may end the story from this line number on. */
const END_FROM_LINE = 8;
/** The story always ends with this line number. */
const MAX_LINES = 20;
/** How many openings or dare words Paeonia suggests at once. */
export const CHOICE_COUNT = 3;

/** Source files: `backend/games/story-chain/openings/<language>.json`. */
export const STORY_OPENINGS: Record<GameLanguage, readonly StoryOpening[]> = {
  en: enOpenings.openings,
  nb: nbOpenings.openings,
};

/** Source files: `backend/games/story-chain/words/<language>.json`. */
export const STORY_WORDS: Record<GameLanguage, readonly StoryWord[]> = {
  en: enWords.words,
  nb: nbWords.words,
};

/** From this line number on, the writer may make the line the last one. */
export function canEndAt(lineNumber: number): boolean {
  return lineNumber >= END_FROM_LINE;
}

/** The last line is forced at this line number. */
export function mustEndAt(lineNumber: number): boolean {
  return lineNumber >= MAX_LINES;
}

// --- Tables -----------------------------------------------------------------

export type StoryChainGame = Doc<"story_chain_games">;
export type Story = Doc<"story_chain_stories">;
export type ContentKind = Doc<"story_chain_used">["kind"];

/** The most stories one history page returns. */
export const MAX_HISTORY_PAGE = 50;

export async function getStoryChainGame(ctx: ReaderCtx, coupleId: string): Promise<StoryChainGame | null> {
  return await ctx.db
    .query("story_chain_games")
    .withIndex("by_couple_id", (q) => q.eq("couple_id", coupleId))
    .unique();
}

/** Each game change, including the separate key-loss reset, advances `version`. */
export async function patchStoryChainGame(
  ctx: WriterCtx,
  game: StoryChainGame,
  patch: Partial<Omit<StoryChainGame, "_id" | "_creationTime" | "id" | "version">>,
): Promise<void> {
  await ctx.db.patch(game._id, { ...patch, version: game.version + 1, updated_at: nowIso() });
}

export async function patchStory(
  ctx: WriterCtx,
  story: Story,
  patch: Partial<Omit<Story, "_id" | "_creationTime" | "id">>,
): Promise<void> {
  await ctx.db.patch(story._id, { ...patch, updated_at: nowIso() });
}

/** A story as the app reads it. Only the caller's own seen mark leaves the server. */
export function storyJson(story: Story, userId: string) {
  return {
    id: story.id,
    story_number: story.story_number,
    starter_user_id: story.starter_user_id,
    opening_id: story.opening_id ?? null,
    opening_text: story.opening_text ?? null,
    ...(story.opening_revision && { opening_revision: story.opening_revision }),
    state: story.state,
    lines: story.lines.map((line) => ({
      id: line.id,
      number: line.number,
      author_user_id: line.author_user_id,
      text: line.text,
      ...(line.revision && { revision: line.revision }),
      dare_word: line.dare_word ?? null,
      created_at: line.created_at,
    })),
    last_line_user_id: story.last_line_user_id ?? null,
    title: story.title ?? null,
    ...(story.title_revision && { title_revision: story.title_revision }),
    titled_by_user_id: story.titled_by_user_id ?? null,
    finished_at: story.finished_at ?? null,
    seen_by_me: story.seen_by.includes(userId),
    created_at: story.created_at,
    updated_at: story.updated_at,
  };
}

// --- Openings and dare words --------------------------------------------------

async function usedIds(ctx: ReaderCtx, gameId: string, kind: ContentKind, language: GameLanguage): Promise<Set<string>> {
  const rows = await ctx.db
    .query("story_chain_used")
    .withIndex("by_game_id_language_kind", (q) => q.eq("game_id", gameId).eq("language", language).eq("kind", kind))
    .collect();
  return new Set(rows.map((row) => row.content_id));
}

/** The phone shuffles the public catalog using the couple's secret and filters used
 * entries by their keyed tags. Plaintext ids never enter this feed. */
export async function protectedChoices(ctx: ReaderCtx, game: StoryChainGame, kind: ContentKind, language: GameLanguage) {
  const used = await usedIds(ctx, game.id, kind, language);
  return {
    choice_language: language,
    used_choice_tags: [...used].filter((tag) => /^[0-9a-f]{64}$/.test(tag)),
    opening_choices: kind === "opening" ? STORY_OPENINGS[language].map(({ id, text }) => ({ opening_id: id, text })) : null,
    word_choices: kind === "word" ? STORY_WORDS[language].map(({ id, text }) => ({ word_id: id, word: text })) : null,
  };
}

/**
 * Records that the couple used an opening or a word. When fewer than three unused entries were
 * left, the choices had started over, so the old rows go first.
 */
export async function markContentUsed(
  ctx: WriterCtx,
  game: StoryChainGame,
  kind: ContentKind,
  language: GameLanguage,
  contentId: string,
): Promise<void> {
  const rows = await ctx.db
    .query("story_chain_used")
    .withIndex("by_game_id_language_kind", (q) => q.eq("game_id", game.id).eq("language", language).eq("kind", kind))
    .collect();
  const poolSize = (kind === "opening" ? STORY_OPENINGS : STORY_WORDS)[language].length;
  if (poolSize - rows.length < CHOICE_COUNT) {
    for (const row of rows) await ctx.db.delete(row._id);
  } else if (rows.some((row) => row.content_id === contentId)) {
    return;
  }
  await ctx.db.insert("story_chain_used", {
    game_id: game.id,
    couple_id: game.couple_id,
    language,
    kind,
    content_id: contentId,
    created_at: nowIso(),
  });
}

/** The step token of a reminder: the turn it is for. The push privacy check only lets `turn_<number>_<number>` through. */
export function reminderStep(game: Pick<StoryChainGame, "story_count" | "turn_number">): string {
  return `turn_${game.story_count}_${game.turn_number}`;
}

// --- Hooks for the shared games code ----------------------------------------------

export const storyChainBackend: GameBackend = {
  /**
   * A turn push names the line that passed the turn (`round_id`), and it stays wanted while that
   * line is still the newest of the current story and the turn is still the recipient's. A result
   * push names the story (the story was named) and needs it finished and not yet seen by its
   * last writer.
   */
  async pushStillWanted(ctx, push, payload, recipientUserId) {
    const gameId = typeof payload.game_id === "string" ? payload.game_id : null;
    const roundId = typeof payload.round_id === "string" ? payload.round_id : null;
    const game = gameId ? await getByUuid(ctx, "story_chain_games", gameId) : null;
    if (game && game.couple_id !== payload.couple_id) return false;
    switch (push) {
      case "game_turn_ready": {
        if (game === null || game.turn_user_id !== recipientUserId || !game.current_story_id) return false;
        const story = await getByUuid(ctx, "story_chain_stories", game.current_story_id);
        return (
          story !== null &&
          story.couple_id === game.couple_id && story.game_id === game.id &&
          story.lines.at(-1)?.id === roundId &&
          game.state === (payload.step === "last_line" ? "titling" : "writing")
        );
      }
      case "game_result": {
        const story = roundId ? await getByUuid(ctx, "story_chain_stories", roundId) : null;
        return story !== null && story.game_id === game?.id && story.couple_id === payload.couple_id &&
          story.state === "finished" && !story.seen_by.includes(recipientUserId);
      }
      case "game_turn_reminder":
        // The same person can hold a fresh turn after key loss. Old clients have no step.
        if (!game || game.turn_user_id !== recipientUserId || game.turn_reminder_sent_at === undefined) return false;
        return payload.step === reminderStep(game) ||
          (payload.step === undefined && !(await currentEncryptionEpoch(ctx, game.couple_id)));
      case "game_invite":
        return true;
    }
  },

  /** The couple's one game, when it is the user's turn or the newest finished story is unseen by them. */
  async waitingFor(ctx, coupleId, userId) {
    const game = await getStoryChainGame(ctx, coupleId);
    if (!game) return [];
    if (game.turn_user_id === userId) return [{ kind: "story_chain", key: `turn:${game.id}:${game.turn_started_at}` }];
    const finished = await ctx.db
      .query("story_chain_stories")
      .withIndex("by_game_id_story_number", (q) => q.eq("game_id", game.id))
      .order("desc")
      .filter((q) => q.and(q.eq(q.field("couple_id"), coupleId), q.eq(q.field("state"), "finished")))
      .first();
    return finished !== null && !finished.seen_by.includes(userId) ? [{ kind: "story_chain", key: `result:${finished.id}` }] : [];
  },

  coupleRows: [
    (ctx, coupleId) => ctx.db.query("story_chain_games").withIndex("by_couple_id", (q) => q.eq("couple_id", coupleId)),
    (ctx, coupleId) => ctx.db.query("story_chain_stories").withIndex("by_couple_id_story_number", (q) => q.eq("couple_id", coupleId)),
    (ctx, coupleId) => ctx.db.query("story_chain_used").withIndex("by_couple_id", (q) => q.eq("couple_id", coupleId)),
  ],

  /**
   * The single reminder for a turn that waited 72 hours. `turn_reminder_sent_at` is set first and
   * cleared only when a new turn begins, so a turn never gets two reminders.
   */
  async sendDueTurnReminders(ctx, now, limit) {
    const due = await ctx.db
      .query("story_chain_games")
      .withIndex("by_turn_reminder_sent_at_turn_started_at", (q) =>
        q.eq("turn_reminder_sent_at", undefined).lte("turn_started_at", addMs(now, -TURN_REMINDER_AFTER_MS)),
      )
      .take(limit);
    const sent = await remindEachTurn("story_chain", due, async (game) => {
      await ctx.db.patch(game._id, { turn_reminder_sent_at: now });
      if (!(await canAccessCoupleContent(ctx, game.turn_user_id, game.couple_id))) return 0;
      const partner = (await listActiveMembers(ctx, game.couple_id)).find((member) => member.user_id !== game.turn_user_id);
      if (!partner) return 0;
      return await enqueueGamePush(ctx, {
        kind: "game_turn_reminder",
        game_kind: "story_chain",
        couple_id: game.couple_id,
        game_id: game.id,
        ...(await currentEncryptionEpoch(ctx, game.couple_id) && { step: reminderStep(game) }),
        actor_user_id: partner.user_id,
        recipient_user_id: game.turn_user_id,
        dedupe_key: `game_turn_reminder:story_chain:${game.id}:${game.turn_started_at}`,
      });
    });
    return { sent, checked: due.length };
  },
};
