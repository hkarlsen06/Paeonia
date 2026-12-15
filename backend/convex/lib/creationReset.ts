import type { WriterCtx } from "./db";
import { currentEncryptionEpoch } from "./encryption";
import { getCorpseGame, type CorpseGame } from "./exquisiteCorpse";
import { getStoryChainGame, type StoryChainGame } from "./storyChain";
import { addMs } from "./time";

// Hidden and seen waits use the turn start as their identity, even for the same player.
function nextTurn(previous: string, now: string) {
  return previous === now ? addMs(now, 1) : now;
}

/**
 * Called only on acceptance of an epoch after key loss. A normal grant or rotation can
 * still resume the old turn. Keep authored rows and their ordinals for export and dedup,
 * but never mark an unfinished creation finished: that would reveal folded drawings.
 */
export async function resetCreations(ctx: WriterCtx, coupleId: string, now: string): Promise<void> {
  const epoch = await currentEncryptionEpoch(ctx, coupleId);
  if (!epoch?.accepted_by || !epoch.acceptance) return;
  const [story, figure] = await Promise.all([getStoryChainGame(ctx, coupleId), getCorpseGame(ctx, coupleId)]);
  if (story) await detachStory(ctx, story, now);
  if (figure) await detachFigure(ctx, figure, now);
}

/** The current story leaves the game unfinished, and the turn's player picks a new opening. */
export async function detachStory(ctx: WriterCtx, story: StoryChainGame, now: string): Promise<boolean> {
  if (story.state === "choosing_opening") return false;
  await ctx.db.patch(story._id, {
    state: "choosing_opening",
    current_story_id: undefined,
    turn_number: story.turn_number + 1,
    turn_started_at: nextTurn(story.turn_started_at, now),
    turn_reminder_sent_at: undefined,
    version: story.version + 1,
    updated_at: now,
  });
  return true;
}

/** The current figure leaves the game unfinished, and the next number starts from a head. */
export async function detachFigure(ctx: WriterCtx, figure: CorpseGame, now: string): Promise<boolean> {
  if (figure.figure_id === undefined) return false;
  await ctx.db.patch(figure._id, {
    figure_id: undefined,
    figure_number: figure.figure_number + 1,
    part_index: 0,
    turn_started_at: nextTurn(figure.turn_started_at, now),
    turn_reminder_sent_at: undefined,
    version: figure.version + 1,
    updated_at: now,
  });
  return true;
}
