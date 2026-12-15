import { v } from "convex/values";
import type { Doc } from "./_generated/dataModel";
import { query } from "./_generated/server";
import { getCurrentEntitledCoupleId } from "./lib/access";
import { requireUserId } from "./lib/auth";
import { encryptionRequired, refuseEncryption } from "./lib/encryption";
import { isSharedRound, loadQuestionRounds, type QuestionRound } from "./lib/dailyQuestionRounds";
import { isLive, isVisibleAnswer } from "./lib/dailyQuestions";
import type { ReaderCtx } from "./lib/db";
import { getByUuid } from "./lib/db";
import {
  containsEveryToken,
  matchesWordPrefixes,
  searchQueryText,
  searchTokens,
  snippetOf,
} from "./lib/search";
import { literals } from "./lib/validators";

/** The most results of one kind. The app shows the first few and offers the rest. */
const RESULTS_PER_KIND = 30;
/** How many hits a search index returns before the rules below drop some. */
const CANDIDATES = 90;
/** The newest Story Chain stories that are read for text. A couple writes a few of these a month. */
const STORY_SCAN = 200;

type QuestionInfo = {
  rounds: QuestionRound[];
  roundsByInstanceId: Map<string, QuestionRound>;
  /** Both partners answered in some round, which is what opens the question's page. */
  shared: boolean;
  topic_key: string | null;
  topic_title: string | null;
};

type MessageTarget = {
  question_id: string | null;
  memory_id: string | null;
  story_id: string | null;
  context_title: string | null;
  topic_title: string | null;
};

/** One search over the signed-in couple's content. Every lookup is remembered for the call. */
class CoupleSearch {
  private readonly prompts = new Map<string, Promise<string | null>>();
  private readonly questions = new Map<string, Promise<QuestionInfo>>();
  private readonly versions = new Map<string, Promise<Doc<"question_versions"> | null>>();
  private readonly instances = new Map<string, Promise<Doc<"daily_question_instances"> | null>>();
  private readonly answersById = new Map<string, Doc<"daily_question_answers">>();
  private readonly days = new Map<string, Promise<Doc<"couple_days"> | null>>();
  private readonly questionDocs = new Map<string, Promise<Doc<"questions"> | null>>();
  private readonly collections = new Map<string, Promise<Doc<"question_collections"> | null>>();
  private topicCatalogsPromise: Promise<Map<string, Doc<"topic_catalog">>> | null = null;
  private readonly threads = new Map<string, Promise<Doc<"conversation_threads"> | null>>();
  private readonly targets = new Map<string, Promise<MessageTarget | null>>();
  private readonly text: string;

  constructor(
    private readonly ctx: ReaderCtx,
    private readonly userId: string,
    private readonly coupleId: string,
    private readonly locale: "en" | "nb",
    private readonly tokens: string[],
  ) {
    this.text = searchQueryText(tokens);
  }

  private getPromptText(versionId: string): Promise<string | null> {
    let pending = this.prompts.get(versionId);
    if (!pending) {
      pending = this.ctx.db
        .query("question_version_localizations")
        .withIndex("by_question_version_id_locale", (q) =>
          q.eq("question_version_id", versionId).eq("locale", this.locale),
        )
        .unique()
        .then((loc) => loc?.prompt ?? null);
      this.prompts.set(versionId, pending);
    }
    return pending;
  }

  private getVersion(versionId: string): Promise<Doc<"question_versions"> | null> {
    let pending = this.versions.get(versionId);
    if (!pending) {
      pending = getByUuid(this.ctx, "question_versions", versionId);
      this.versions.set(versionId, pending);
    }
    return pending;
  }

  private getInstance(instanceId: string): Promise<Doc<"daily_question_instances"> | null> {
    let pending = this.instances.get(instanceId);
    if (!pending) {
      pending = getByUuid(this.ctx, "daily_question_instances", instanceId);
      this.instances.set(instanceId, pending);
    }
    return pending;
  }

  private getThread(threadId: string): Promise<Doc<"conversation_threads"> | null> {
    let pending = this.threads.get(threadId);
    if (!pending) {
      pending = getByUuid(this.ctx, "conversation_threads", threadId);
      this.threads.set(threadId, pending);
    }
    return pending;
  }

  private getQuestionDoc(questionId: string): Promise<Doc<"questions"> | null> {
    let pending = this.questionDocs.get(questionId);
    if (!pending) {
      pending = getByUuid(this.ctx, "questions", questionId);
      this.questionDocs.set(questionId, pending);
    }
    return pending;
  }

  private getCollection(collectionId: string): Promise<Doc<"question_collections"> | null> {
    let pending = this.collections.get(collectionId);
    if (!pending) {
      pending = getByUuid(this.ctx, "question_collections", collectionId);
      this.collections.set(collectionId, pending);
    }
    return pending;
  }

  private getTopicCatalogs(): Promise<Map<string, Doc<"topic_catalog">>> {
    if (!this.topicCatalogsPromise) {
      this.topicCatalogsPromise = this.ctx.db
        .query("topic_catalog")
        .collect()
        .then((rows) => new Map(rows.map((row) => [row.collection_id, row])));
    }
    return this.topicCatalogsPromise;
  }

  private question(questionId: string): Promise<QuestionInfo> {
    let pending = this.questions.get(questionId);
    if (!pending) {
      pending = (async () => {
        const rounds = await loadQuestionRounds(this.ctx, this.coupleId, questionId, [], undefined, this.days);
        for (const round of rounds) {
          if (!this.instances.has(round.instance.id)) {
            this.instances.set(round.instance.id, Promise.resolve(round.instance));
          }
          for (const answer of round.answers) {
            this.answersById.set(answer.id, answer);
          }
        }
        const shared = rounds.some(isSharedRound);
        if (!shared) {
          return {
            rounds,
            roundsByInstanceId: new Map(rounds.map((round) => [round.instance.id, round])),
            shared: false,
            topic_key: null,
            topic_title: null,
          };
        }
        const topicCollectionId = rounds.find((r) => r.instance.topic_collection_id !== undefined)?.instance.topic_collection_id;
        const collectionId =
          topicCollectionId ?? (await this.getQuestionDoc(questionId))?.collection_id;
        if (collectionId === undefined) {
          return {
            rounds,
            roundsByInstanceId: new Map(rounds.map((round) => [round.instance.id, round])),
            shared: true,
            topic_key: null,
            topic_title: null,
          };
        }
        const catalog = (await this.getTopicCatalogs()).get(collectionId) ?? null;
        if (catalog) {
          return {
            rounds,
            roundsByInstanceId: new Map(rounds.map((round) => [round.instance.id, round])),
            shared: true,
            topic_key: catalog.key,
            topic_title: this.locale === "nb" ? catalog.title_nb : catalog.title_en,
          };
        }
        const collection = await this.getCollection(collectionId);
        const topic = collection?.kind === "topic" ? collection : null;
        return {
          rounds,
          roundsByInstanceId: new Map(rounds.map((round) => [round.instance.id, round])),
          shared: true,
          topic_key: topic?.key ?? null,
          topic_title: null,
        };
      })();
      this.questions.set(questionId, pending);
    }
    return pending;
  }

  /** The wording of the question's newest round, in the viewer's language. */
  private async prompt(info: QuestionInfo): Promise<string | null> {
    const newest = info.rounds.at(-1);
    return newest ? await this.getPromptText(newest.instance.question_version_id) : null;
  }

  /** Questions the couple has talked about, found by their wording. */
  async findQuestions() {
    const hits = await this.ctx.db
      .query("question_version_localizations")
      .withSearchIndex("search_prompt", (q) => q.search("prompt", this.text).eq("locale", this.locale))
      .take(CANDIDATES);
    for (const hit of hits) {
      if (!this.prompts.has(hit.question_version_id)) {
        this.prompts.set(hit.question_version_id, Promise.resolve(hit.prompt));
      }
    }
    const matchingHits = hits.filter((hit) => matchesWordPrefixes(hit.prompt, this.tokens));
    const versions = await Promise.all(matchingHits.map((hit) => this.getVersion(hit.question_version_id)));
    const uniqueCandidates: Array<{ hit: (typeof matchingHits)[number]; questionId: string }> = [];
    const seenQuestions = new Set<string>();
    for (let i = 0; i < matchingHits.length; i += 1) {
      const version = versions[i];
      if (!version || seenQuestions.has(version.question_id)) continue;
      seenQuestions.add(version.question_id);
      uniqueCandidates.push({ hit: matchingHits[i]!, questionId: version.question_id });
    }
    const infos = await Promise.all(uniqueCandidates.map((c) => this.question(c.questionId)));
    const rows = [];
    for (let i = 0; i < uniqueCandidates.length; i += 1) {
      const { hit, questionId } = uniqueCandidates[i]!;
      const info = infos[i]!;
      // Only wording the couple saw, and only a question whose page opens.
      if (!info.shared || !info.rounds.some((round) => round.instance.question_version_id === hit.question_version_id)) {
        continue;
      }
      rows.push({
        question_id: questionId,
        prompt: hit.prompt,
        topic_key: info.topic_key,
        topic_title: info.topic_title,
        local_date: info.rounds.at(-1)!.day.local_date,
        round_count: info.rounds.length,
      });
    }
    return rows.sort((a, b) => (a.local_date < b.local_date ? 1 : a.local_date > b.local_date ? -1 : 0)).slice(0, RESULTS_PER_KIND);
  }

  /**
   * Text answers the viewer may read: their own, and the partner's in a round the viewer
   * answered too (the reveal rule of the question page).
   */
  async findAnswers() {
    const hits = await this.ctx.db
      .query("daily_answer_text")
      .withSearchIndex("search_body", (q) => q.search("body", this.text).eq("couple_id", this.coupleId))
      .take(CANDIDATES);
    const matchingHits = hits.filter((hit) => matchesWordPrefixes(hit.body, this.tokens));
    const maybeRows = await Promise.all(
      matchingHits.map(async (hit) => {
        const answer =
          this.answersById.get(hit.answer_id) ??
          (await getByUuid(this.ctx, "daily_question_answers", hit.answer_id));
        if (!isVisibleAnswer(answer)) return null;
        const instance = await this.getInstance(answer.instance_id);
        if (!instance || !isLive(instance) || instance.couple_id !== this.coupleId) return null;
        const info = await this.question(instance.question_id);
        if (!info.shared) return null;
        const round = info.roundsByInstanceId.get(instance.id);
        if (!round) return null;
        // Caller already holds entitled couple access, so reveal depends only on own answer or viewer answering this round.
        const canView =
          answer.user_id === this.userId || round.answers.some((entry) => entry.user_id === this.userId);
        if (!canView) return null;
        const promptText = await this.getPromptText(instance.question_version_id);
        if (promptText === null) return null;
        return {
          answer_id: answer.id,
          instance_id: instance.id,
          question_id: instance.question_id,
          author_user_id: answer.user_id,
          snippet: snippetOf(hit.body, this.tokens),
          prompt: promptText,
          topic_key: info.topic_key,
          topic_title: info.topic_title,
          local_date: round.day.local_date,
          answered_at: answer.created_at,
        };
      }),
    );
    return newestFirst(
      maybeRows.filter((row): row is NonNullable<typeof row> => row !== null),
      (row) => row.answered_at,
    );
  }

  /** What a message belongs to, or null when the app has no screen for it or the viewer cannot open it. */
  private messageTarget(thread: Doc<"conversation_threads">): Promise<MessageTarget | null> {
    let pending = this.targets.get(thread.id);
    if (!pending) {
      pending = this.loadMessageTarget(thread);
      this.targets.set(thread.id, pending);
    }
    return pending;
  }

  private async loadMessageTarget(thread: Doc<"conversation_threads">): Promise<MessageTarget | null> {
    // A new thread kind adds a case here, and its messages join the results.
    switch (thread.kind) {
      case "daily_question": {
        const link = await this.ctx.db
          .query("daily_question_threads")
          .withIndex("by_thread_id", (q) => q.eq("thread_id", thread.id))
          .unique();
        const info = link ? await this.question(link.question_id) : null;
        if (!link || !info?.shared) return null;
        return {
          question_id: link.question_id,
          memory_id: null,
          story_id: null,
          context_title: await this.prompt(info),
          topic_title: info.topic_title,
        };
      }
      case "memory": {
        const link = await this.ctx.db
          .query("memory_threads")
          .withIndex("by_thread_id", (q) => q.eq("thread_id", thread.id))
          .unique();
        const memory = link ? await getByUuid(this.ctx, "memories", link.memory_id) : null;
        if (
          !memory ||
          memory.couple_id !== this.coupleId ||
          memory.deleted_at !== undefined ||
          memory.moderation_status !== "visible"
        ) {
          return null;
        }
        return { question_id: null, memory_id: memory.id, story_id: null, context_title: memory.title, topic_title: null };
      }
      case "couple":
        // The couple chat is about nothing in particular, so it has no title to show.
        return { question_id: null, memory_id: null, story_id: null, context_title: null, topic_title: null };
      case "story": {
        // The replies outlive the story's 24 hours on Home, but not the story itself.
        const link = await this.ctx.db
          .query("story_threads")
          .withIndex("by_thread_id", (q) => q.eq("thread_id", thread.id))
          .unique();
        const story = link ? await getByUuid(this.ctx, "stories", link.story_id) : null;
        if (!story || story.couple_id !== this.coupleId || story.deleted_at !== undefined) return null;
        return { question_id: null, memory_id: null, story_id: story.id, context_title: story.caption ?? null, topic_title: null };
      }
      default:
        return null;
    }
  }

  /** Chat messages in the couple's visible threads. */
  async findMessages() {
    const hits = await this.ctx.db
      .query("thread_messages")
      .withSearchIndex("search_body", (q) => q.search("body", this.text).eq("couple_id", this.coupleId))
      .take(CANDIDATES);
    const matchingHits = hits.filter(
      (hit) =>
        hit.body !== undefined &&
        hit.deleted_at === undefined &&
        hit.moderation_status === "visible" &&
        matchesWordPrefixes(hit.body, this.tokens),
    );
    const maybeRows = await Promise.all(
      matchingHits.map(async (hit) => {
        const thread = await this.getThread(hit.thread_id);
        if (
          !thread ||
          thread.couple_id !== this.coupleId ||
          thread.deleted_at !== undefined ||
          thread.moderation_status !== "visible"
        ) {
          return null;
        }
        const target = await this.messageTarget(thread);
        if (!target) return null;
        return {
          message_id: hit.id,
          thread_id: thread.id,
          thread_kind: thread.kind,
          sender_user_id: hit.sender_user_id,
          snippet: snippetOf(hit.body!, this.tokens),
          created_at: hit.created_at,
          ...target,
        };
      }),
    );
    return newestFirst(
      maybeRows.filter((row): row is NonNullable<typeof row> => row !== null),
      (row) => row.created_at,
    );
  }

  /** Finished Story Chain stories, by title, opening and lines. */
  async findStoryChain() {
    const stories = await this.ctx.db
      .query("story_chain_stories")
      .withIndex("by_couple_id_story_number", (q) => q.eq("couple_id", this.coupleId))
      .order("desc")
      .take(STORY_SCAN);
    const rows = [];
    for (const story of stories) {
      if (story.state !== "finished") continue;
      const parts = [story.title, story.opening_text, ...story.lines.map((line) => line.text)].filter(
        (part): part is string => part !== undefined && part !== "",
      );
      if (!containsEveryToken(parts.join("\n"), this.tokens)) continue;
      const shown = parts.find((part) => this.tokens.some((token) => part.toLowerCase().includes(token))) ?? parts[0];
      rows.push({
        story_id: story.id,
        story_number: story.story_number,
        title: story.title ?? null,
        snippet: snippetOf(shown, this.tokens),
        finished_at: story.finished_at ?? story.updated_at,
      });
      if (rows.length === RESULTS_PER_KIND) break;
    }
    return rows;
  }
}

function newestFirst<T>(rows: T[], timestamp: (row: T) => string): T[] {
  return rows
    .sort((a, b) => (timestamp(a) < timestamp(b) ? 1 : timestamp(a) > timestamp(b) ? -1 : 0))
    .slice(0, RESULTS_PER_KIND);
}

/**
 * Search over what the signed-in couple wrote and shared, for the Search screen. The caller
 * must be an active member of an entitled couple, and the couple comes from the session.
 *
 * Memories and stories are not here. The phone keeps them and searches them itself. Their chats are
 * here: comments on a memory and replies to a story open that memory's or story's chat.
 * Everything here follows what the question page and the chats show:
 * - A partner's answer appears only in a round the caller answered too.
 * - A question, answer or message appears only when the question's page can open, which
 *   needs a round where both partners answered.
 * - Removed and hidden answers, messages, threads, memories and stories never appear, and neither does a
 *   message its sender took back (the text is gone from the row, so the index cannot find it).
 *
 * The search indexes match the start of words, so "sun" finds "sunset" but "set" does not.
 * `p_locale` picks the wording of questions. A query shorter than two letters finds nothing.
 */
export const search_couple_content = query({
  args: { p_query: v.string(), p_locale: literals("en", "nb") },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    if (await encryptionRequired(ctx, userId)) return refuseEncryption();
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const tokens = searchTokens(args.p_query);
    if (tokens.length === 0) return { questions: [], answers: [], messages: [], story_chain: [] };
    const search = new CoupleSearch(ctx, userId, coupleId, args.p_locale, tokens);
    // Run `findQuestions` before `findAnswers` so answers on matched questions reuse already-loaded
    // instances and visible answers without duplicate DB lookups, while messages & stories run in parallel.
    const [questionsAndAnswers, messages, story_chain] = await Promise.all([
      (async () => {
        const questions = await search.findQuestions();
        const answers = await search.findAnswers();
        return { questions, answers };
      })(),
      search.findMessages(),
      search.findStoryChain(),
    ]);
    return { questions: questionsAndAnswers.questions, answers: questionsAndAnswers.answers, messages, story_chain };
  },
});
