// The live queries the app keeps open while foregrounded, one Convex WebSocket per phone, through the
// same `convex` client library the backend pins. scripts/load-test/run starts it and sends one line per
// couple on stdin. It follows each phone's screen schedule: the app-wide feeds always, and the chat,
// Us or Games feeds for the open tab (held 30 s after leaving, as LiveSyncCoordinator does). Cursor
// feeds walk their pages and read the last 10 s again, as LiveFeedOverlap does. Results stay sealed:
// this process counts updates and notes when a message id first reaches each phone. It prints one
// JSON line per event, never a token or content.
import { createInterface } from "node:readline";
import { createRequire } from "node:module";

const require = createRequire(new URL("../../backend/package.json", import.meta.url));
const { ConvexClient } = require("convex/browser");
const { makeFunctionReference } = require("convex/server");

const lowest = "00000000-0000-0000-0000-000000000000";
const emit = (row) => process.stdout.write(JSON.stringify({ t: Date.now(), ...row }) + "\n");
const counts = { updates: {}, errors: {}, subscribes: 0 };
let config;

function bump(table, key) {
  table[key] = (table[key] ?? 0) + 1;
}

async function token(person) {
  const response = await fetch(`${config.broker}?u=${person}`, { headers: { "X-Load-Key": config.key } });
  if (!response.ok) throw new Error(`broker ${response.status}`);
  return (await response.json()).jwt;
}

/** Ids in a result that name messages, so delivery can be timed against the sender's log. */
function messageIds(value, found = new Set(), depth = 0) {
  if (depth > 6 || value === null || typeof value !== "object") return found;
  if (Array.isArray(value)) {
    for (const item of value) messageIds(item, found, depth + 1);
    return found;
  }
  for (const [key, item] of Object.entries(value)) {
    if ((key === "last_message_id" || key === "message_id") && typeof item === "string") found.add(item.toLowerCase());
    else messageIds(item, found, depth + 1);
  }
  return found;
}

class Phone {
  constructor(couple, slot, person) {
    this.couple = couple;
    this.slot = slot;
    this.client = new ConvexClient(config.host, { skipConvexDeploymentUrlCheck: true, unsavedChangesWarning: false });
    this.client.setAuth(() => token(person.person));
    this.feeds = new Map();
    this.seen = new Set();
  }

  /** One live query. Returns a function that ends it. */
  watch(path, args, onValue) {
    counts.subscribes += 1;
    const stop = this.client.onUpdate(
      makeFunctionReference(path),
      args,
      (value) => {
        bump(counts.updates, path);
        if (path.startsWith("threads:")) {
          for (const id of messageIds(value)) {
            if (!this.seen.has(id)) {
              this.seen.add(id);
              emit({ k: "seen", c: this.couple.n, d: this.slot, id });
            }
          }
        }
        onValue?.(value);
      },
      (error) => {
        bump(counts.errors, path);
        emit({ k: "suberr", c: this.couple.n, d: this.slot, p: path, err: String(error?.data?.code ?? error?.message ?? error).slice(0, 80) });
      },
    );
    return () => stop();
  }

  /** A cursor feed: walk pages while results have rows, listen on the empty page, reread 10 s back once. */
  pager(path, rowsOf, cursorArgs) {
    let stop = null;
    let cursor = null;
    let timer = null;
    const read = (from) => {
      stop?.();
      stop = this.watch(path, from ? cursorArgs(from) : {}, (value) => {
        const rows = rowsOf(value);
        if (!rows.length) return;
        const last = rows[rows.length - 1];
        const next = { updated: last.updated_at, id: String(last.id ?? last.thread_id ?? last.story_id ?? last.memory_id ?? lowest) };
        if (!next.updated || (cursor && next.updated <= cursor.updated && next.id <= cursor.id)) return;
        cursor = next;
        queueMicrotask(() => read(next));
        if (!timer) {
          timer = setTimeout(() => {
            timer = null;
            const back = new Date(Date.parse(cursor.updated) - 10_000).toISOString();
            read({ updated: back, id: lowest });
          }, 10_000);
        }
      });
    };
    read(null);
    return () => {
      clearTimeout(timer);
      stop?.();
    };
  }

  appWide() {
    const c = this.couple;
    const day = { stop: this.watch("daily:get_today_daily_challenge_snapshot", { p_day_key: crypto.randomUUID() }, (rows) => {
      const id = rows?.[0]?.couple_day_id;
      if (id && !this.dayFeed) this.dayFeed = this.watch("daily:get_daily_challenge_snapshot", { p_couple_day_id: id });
    }) };
    return [
      day.stop,
      () => this.dayFeed?.(),
      this.watch("access:get_access_snapshot", {}),
      this.watch("relationship:get_relationship_sync_events", { p_limit: 100 }),
      this.watch("location:get_partner_location_visibility", { p_couple_id: c.coupleId }),
      this.watch("widget:get_widget_canvas", { p_couple_id: c.coupleId.toUpperCase() }),
      this.watch("letters:get_letters", {}),
      this.watch("favorites:list_favorites", {}),
      this.watch("badges:get_badges", { p_refresh_key: crypto.randomUUID() }),
      this.watch("encryption:directory_state", {}),
      this.watch("appPresence:get_partner_presence", {}),
      this.watch("memberStatus:get_partner_status", {}),
      this.watch("calls:get_live_call", {}),
      this.watch("calls:get_call_context", {}),
      this.pager("threads:get_conversation_threads", (rows) => rows ?? [],
        (from) => ({ p_updated_after: from.updated, p_cursor_thread_id: from.id })),
      this.pager("stories:get_stories", (value) => value?.stories ?? [],
        (from) => ({ p_updated_after: from.updated, p_cursor_story_id: from.id })),
    ];
  }

  screen(name) {
    const c = this.couple;
    switch (name) {
      case "chat":
        if (!c.threadId) return [];
        return [
          this.watch("threads:get_thread_messages", { p_thread_id: c.threadId, p_limit: 50 }),
          this.watch("chatPresence:get_chat_presence", { p_couple_id: c.coupleId, p_subject_kind: "couple" }),
        ];
      case "games":
        return [
          "games:get_games_overview", "boardGames:get_board_game_marks", "boardGames:get_board_games",
          "drawAndGuess:get_draw_and_guess", "storyChain:get_story_chain", "mindMeld:get_mind_meld",
          "piccante:get_piccante", "consensio:get_consensio", "guessMySpot:get_guess_my_spot",
          "exquisiteCorpse:get_exquisite_corpse", "reactions:get_reactions",
        ].map((path) => this.watch(path, path === "reactions:get_reactions" ? { p_after: null } : {}));
      default:
        return [
          ...["hearts:get_hearts", "visits:get_visits", "widgetPhotos:get_widget_photos",
            "countdowns:get_countdowns", "callPlans:get_call_plans"].map((path) => this.watch(path, {})),
          this.watch("reactions:get_reactions", { p_after: null }),
          this.pager("memories:get_memories", (rows) => rows ?? [],
            (from) => ({ p_updated_after: from.updated, p_cursor_memory_id: from.id })),
        ];
    }
  }

  async run(schedule, start, seconds) {
    await new Promise((resolve) => setTimeout(resolve, Math.max(0, start - Date.now())));
    const always = this.appWide();
    const lingering = [];
    let open = [];
    for (let index = 0; index < schedule.length; index += 1) {
      const [at, name] = schedule[index];
      const next = index + 1 < schedule.length ? schedule[index + 1][0] : seconds;
      if (at >= seconds) break;
      const leaving = open;
      setTimeout(() => leaving.forEach((stop) => stop()), 30_000);
      lingering.push(...leaving);
      open = this.screen(name);
      await new Promise((resolve) => setTimeout(resolve, Math.max(0, start + Math.min(next, seconds) * 1000 - Date.now())));
    }
    for (const stop of [...always, ...open, ...lingering]) {
      try {
        stop();
      } catch {}
    }
    await this.client.close();
  }
}

function startCouple(line) {
  const couple = { n: line.couple, coupleId: line.couple_id.toLowerCase(), threadId: null };
  const phones = line.people.map((person, slot) => new Phone(couple, slot, person));
  // The chat screen needs the couple thread, which the conversation feed names.
  const probe = phones[0].client.onUpdate(makeFunctionReference("threads:get_conversation_threads"), {}, (rows) => {
    const thread = (rows ?? []).find((row) => row.kind === "couple");
    if (thread) couple.threadId = String(thread.thread_id).toLowerCase();
  });
  setTimeout(() => probe(), 15_000);
  phones.forEach((phone, slot) => phone.run(line.schedule[slot], line.start, line.seconds).catch((error) => {
    emit({ k: "suberr", c: couple.n, d: slot, p: "run", err: String(error?.message ?? error).slice(0, 80) });
  }));
}

setInterval(() => {
  emit({ k: "tick", subscribes: counts.subscribes, updates: counts.updates, errors: counts.errors });
  counts.updates = {};
  counts.errors = {};
  counts.subscribes = 0;
}, 10_000);

const input = createInterface({ input: process.stdin });
input.on("line", (text) => {
  const line = JSON.parse(text);
  if (!config) {
    config = line;
    return;
  }
  if (line.op === "start") startCouple(line);
});
input.on("close", () => setTimeout(() => process.exit(0), 5_000));
