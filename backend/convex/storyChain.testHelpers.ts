import { api } from "./_generated/api";
import type { enrollPair } from "./encryption.testHelpers";
import { sha256Hex } from "./lib/crypto";
import { newUuid } from "./lib/ids";
import { op } from "./media.testing";

export type Writer = Awaited<ReturnType<typeof enrollPair>>["alice"];

/** Pads to a number of bytes, the way the phones fix a sealed field's width. */
const padded = (text: string, bytes: number) => text + " ".repeat(Math.max(0, bytes - new TextEncoder().encode(text).length));

/** The phones keep a story's last line to name as the previous one. The tests keep it here. */
const lastLines = new Map<string, string>();

/** The hex code a phone sends for a catalog entry, so the server only learns that it was used. */
export const choiceTagOf = (kind: string, id: string) => sha256Hex(`story_choice:${kind}:${id}`);

/** The arguments of `start_story`: a catalog opening is sealed with its text, no opening is just the turn. */
export async function startArgs(
  user: Writer, gameId: string, openingId: string | null = null, storyId: string = newUuid(), text?: string, language: "en" | "nb" | null = "en",
) {
  const operation = op();
  const revision = operation.p_client_operation_id;
  return {
    ...operation,
    p_game_id: gameId,
    p_story_id: storyId,
    ...(openingId === null ? {} : {
      p_opening_id: await user.seal("story_opening_id", storyId, revision, padded(openingId, 64)),
      p_opening_text: await user.seal("story_opening", storyId, revision, padded(text ?? `The opening ${openingId}`, 256)),
      p_choice_tag: await choiceTagOf("opening", openingId),
      ...(language === null ? {} : { p_choice_language: language }),
    }),
  };
}

export async function begin(user: Writer, gameId: string, openingId: string | null = null, storyId: string = newUuid(), text?: string) {
  return await user.as.mutation(api.storyChain.start_story, await startArgs(user, gameId, openingId, storyId, text));
}

export type LineOptions = { last?: boolean; dare?: string | null; dareId?: string | null; lineId?: string; previous?: string | null; language?: "en" | "nb" | null };

/** The arguments of `add_story_line`. A dare word is sealed, and a catalog one also carries its id and tag. */
export async function lineArgs(user: Writer, storyId: string, text: string, options: LineOptions = {}) {
  const operation = op();
  const revision = operation.p_client_operation_id;
  const id = options.lineId ?? newUuid();
  const object = `${storyId}:${id}`;
  const previous = options.previous === undefined ? lastLines.get(storyId) : options.previous ?? undefined;
  const dare = options.dare ?? null;
  return {
    id,
    args: {
      ...operation,
      p_story_id: storyId,
      p_line_id: id,
      p_text: await user.seal("story_line", object, revision, text),
      p_is_last: options.last ?? false,
      ...(previous ? { p_previous_line_id: previous } : {}),
      ...(dare === null ? {} : {
        p_dare_word: await user.seal("story_dare", object, revision, padded(dare, 80)),
        ...(options.dareId ? {
          p_dare_word_id: await user.seal("story_dare_id", object, revision, padded(options.dareId, 64)),
          p_choice_tag: await choiceTagOf("word", options.dareId),
          ...(options.language === null ? {} : { p_choice_language: options.language ?? ("en" as const) }),
        } : {}),
      }),
    },
  };
}

export async function write(user: Writer, storyId: string, text: string, options: LineOptions = {}) {
  const { id, args } = await lineArgs(user, storyId, text, options);
  const result = await user.as.mutation(api.storyChain.add_story_line, args);
  lastLines.set(storyId, id);
  return result;
}

export async function name(user: Writer, storyId: string, title: string) {
  const operation = op();
  return await user.as.mutation(api.storyChain.name_story, {
    ...operation,
    p_story_id: storyId,
    p_title: await user.seal("story_title", storyId, operation.p_client_operation_id, title),
  });
}
