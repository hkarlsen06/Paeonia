import { v } from "convex/values";
import type { ReaderCtx } from "./db";
import { encryptionRequired, refuseEncryption, requireSealed } from "./encryption";
import type { GameLanguage } from "./gameWords";
import type { Story } from "./storyChain";
import { gameLanguage } from "./validators";

export const choiceArgs = {
  p_choice_tag: v.optional(v.string()),
  p_choice_language: v.optional(gameLanguage),
};

type Selection = { p_choice_tag?: string; p_choice_language?: GameLanguage };
type Scope = { userId: string; coupleId: string; object: string; revision: string };

export async function protectedStoryWrite(ctx: ReaderCtx, userId: string, ...inputs: (string | null)[]) {
  if (await encryptionRequired(ctx, userId)) return true;
  if (inputs.some((value) => value?.trimStart().startsWith("p1."))) return refuseEncryption();
  return false;
}

/** An enrolled phone can only continue a story once its earlier turns are sealed.
 * Old revisions need not be signed by a currently active device. */
export function requireProtectedStory(story: Story) {
  if (((story.opening_id !== undefined || story.opening_text !== undefined) && !story.opening_revision) ||
      story.lines.some((line) => !line.revision) || (story.title !== undefined && !story.title_revision)) {
    return refuseEncryption();
  }
}

/** Only the phones can compare a selected entry with the public deck. A tag records
 * that an entry was used, without storing its id or a guessable hash of it. */
export function choiceTag(args: Selection, selected: boolean) {
  if (selected) {
    if (!args.p_choice_tag || !/^[0-9a-f]{64}$/.test(args.p_choice_tag)) return refuseEncryption();
    return args.p_choice_tag;
  }
  if (args.p_choice_tag !== undefined || args.p_choice_language !== undefined) return refuseEncryption();
  return undefined;
}

export async function requireStoryField(
  ctx: ReaderCtx, scope: Scope, kind: "story_opening_id" | "story_opening" | "story_line" | "story_dare_id" | "story_dare" | "story_title",
  value: string,
) {
  // A variable size for a chosen catalog item would identify some choices by length alone.
  const maxBytes = {
    story_opening_id: 64, story_opening: 256, story_line: 960, story_dare_id: 64, story_dare: 80, story_title: 160,
  }[kind];
  const { size } = await requireSealed(ctx, value, { ...scope, kind, maxBytes, audience: "s" });
  const minimum = kind === "story_line" ? 2 : kind === "story_title" ? 1 : maxBytes;
  if (size < minimum) return refuseEncryption();
}
