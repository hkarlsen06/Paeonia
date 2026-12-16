import type { ReaderCtx } from "./db";
import type { GameKind } from "./games";
import type { GameTurn } from "./liveActivities";
import { nameForViewer } from "./partnerNames";
import { knownMemberTimeZone } from "./streakDeadlines";
import { parseDate } from "./time";

/** Port of `internal.notification_locale_language`: Norwegian locales map to 'nb', everything else to 'en'. */
export function notificationLocaleLanguage(locale: string | null | undefined): "nb" | "en" {
  const normalized = (locale ?? "").trim().replace(/_/g, "-").toLowerCase();
  const language = normalized.split("-")[0];
  return language === "no" || language === "nb" || language === "nn" ? "nb" : "en";
}

/**
 * One game's lock-screen copy in one language. Name the game and whose turn it is. Never the move,
 * a word, a drawing, or written content.
 */
type GamePushCopy = {
  name: string;
  /** Falls back to the reminder body. */
  turnReadyBody?: string;
  /** For a game that sends `game_result`. `actor` is the partner's name. */
  resultTitle?: (actor: string) => string;
  resultBody?: string;
  /**
   * Copy for one moment of the game, picked by the push's `step` (`enqueueGamePush`), such as
   * `last_line`. It replaces the title and body of any game push that names it.
   */
  steps?: Record<string, { title: (actor: string) => string; body: string }>;
};

/** Every game's copy. The pushes read `payload.game_kind`, and a Live Activity alert names the game (`liveActivityAlert`). */
export const GAME_PUSH_COPY: Record<GameKind, Record<"en" | "nb", GamePushCopy>> = {
  draw_and_guess: {
    en: {
      name: "Draw & Guess",
      turnReadyBody: "Guess what they drew.",
      resultTitle: (actor) => `${actor} guessed your drawing`,
      resultBody: "See how it went.",
    },
    nb: {
      name: "Tegn og gjett",
      turnReadyBody: "Gjett hva som er tegnet.",
      resultTitle: (actor) => `${actor} gjettet tegningen din`,
      resultBody: "Se hvordan det gikk.",
    },
  },
  mind_meld: {
    en: {
      name: "Mind Meld",
      turnReadyBody: "Pick your word.",
      resultTitle: () => "Your words are in",
      resultBody: "See what you both said.",
    },
    nb: {
      name: "Tenk likt",
      turnReadyBody: "Velg ordet ditt.",
      resultTitle: () => "Ordene deres er klare",
      resultBody: "Se hva dere begge sa.",
    },
  },
  story_chain: {
    en: {
      name: "Story Chain",
      turnReadyBody: "Read the newest line and add yours.",
      resultTitle: (actor) => `${actor} named your story`,
      resultBody: "Read the whole story.",
      steps: {
        last_line: { title: (actor) => `${actor} wrote the last line`, body: "Give your story a title." },
      },
    },
    nb: {
      name: "Skrivestafett",
      turnReadyBody: "Les den nyeste linjen og skriv din.",
      resultTitle: (actor) => `${actor} ga historien deres en tittel`,
      resultBody: "Les hele historien.",
      steps: {
        last_line: { title: (actor) => `${actor} skrev den siste linjen`, body: "Gi historien en tittel." },
      },
    },
  },
  exquisite_corpse: {
    en: {
      name: "Odd Creatures",
      resultTitle: (actor) => `${actor} finished your creature`,
      resultBody: "See the whole creature.",
      steps: {
        body: { title: (actor) => `${actor} drew the head`, body: "Your turn to draw the body." },
        legs: { title: (actor) => `${actor} drew the body`, body: "Your turn to draw the legs." },
        feet: { title: (actor) => `${actor} drew the legs`, body: "Your turn to draw the feet." },
      },
    },
    nb: {
      name: "Rare skapninger",
      resultTitle: (actor) => `${actor} gjorde ferdig skapningen deres`,
      resultBody: "Se hele skapningen.",
      steps: {
        body: { title: (actor) => `${actor} har tegnet hodet`, body: "Din tur til å tegne kroppen." },
        legs: { title: (actor) => `${actor} har tegnet kroppen`, body: "Din tur til å tegne beina." },
        feet: { title: (actor) => `${actor} har tegnet beina`, body: "Din tur til å tegne føttene." },
      },
    },
  },
  connect_four: {
    en: {
      name: "Four in a Row",
      turnReadyBody: "Make your move.",
      resultTitle: (actor) => `${actor} finished your game of Four in a Row`,
      resultBody: "See how it ended.",
    },
    nb: {
      name: "Fire på rad",
      turnReadyBody: "Gjør trekket ditt.",
      resultTitle: (actor) => `${actor} avsluttet spillet deres i Fire på rad`,
      resultBody: "Se hvordan det endte.",
    },
  },
  dots_and_boxes: {
    en: {
      name: "Dots and Boxes",
      turnReadyBody: "Make your move.",
      resultTitle: (actor) => `${actor} finished your game of Dots and Boxes`,
      resultBody: "See how it ended.",
    },
    nb: {
      name: "Prikker og streker",
      turnReadyBody: "Gjør trekket ditt.",
      resultTitle: (actor) => `${actor} avsluttet spillet deres i Prikker og streker`,
      resultBody: "Se hvordan det endte.",
    },
  },
  ultimate_tic_tac_toe: {
    en: {
      name: "Ultimate Tic-Tac-Toe",
      turnReadyBody: "Make your move.",
      resultTitle: (actor) => `${actor} finished your game of Ultimate Tic-Tac-Toe`,
      resultBody: "See how it ended.",
    },
    nb: {
      name: "Ultimat bondesjakk",
      turnReadyBody: "Gjør trekket ditt.",
      resultTitle: (actor) => `${actor} avsluttet spillet deres i Ultimat bondesjakk`,
      resultBody: "Se hvordan det endte.",
    },
  },
  ludo: {
    en: {
      name: "Ludo",
      turnReadyBody: "Make your move.",
      resultTitle: (actor) => `${actor} finished your game of Ludo`,
      resultBody: "See how it ended.",
    },
    nb: {
      name: "Ludo",
      turnReadyBody: "Gjør trekket ditt.",
      resultTitle: (actor) => `${actor} avsluttet spillet deres i Ludo`,
      resultBody: "Se hvordan det endte.",
    },
  },
  piccante: {
    en: { name: "Piccante", turnReadyBody: "The chocolates are waiting for you.", resultTitle: actor => `${actor} finished your game of Piccante`, resultBody: "See how it ended." },
    nb: { name: "Piccante", turnReadyBody: "Sjokoladen venter på deg.", resultTitle: actor => `${actor} avsluttet spillet deres i Piccante`, resultBody: "Se hvordan det endte." },
  },
  consensio: {
    en: {
      name: "Consensio",
      turnReadyBody: "Make your guess.",
      resultTitle: (actor) => `${actor} made a guess`,
      resultBody: "See how close they got.",
      steps: {
        guessed: { title: (actor) => `${actor} guessed and left you one to guess`, body: "See how close they got." },
      },
    },
    nb: {
      name: "Consensio",
      turnReadyBody: "Gjør gjetningen din.",
      resultTitle: (actor) => `${actor} har gjettet`,
      resultBody: "Se hvor nær gjetningen var.",
      steps: {
        guessed: { title: (actor) => `${actor} har gjettet og lagt igjen en til deg`, body: "Se hvor nær gjetningen var." },
      },
    },
  },
  guess_my_spot: {
    en: {
      name: "Guess my spot",
      turnReadyBody: "Guess where the photo was taken.",
      resultTitle: (actor) => `${actor} made a guess`,
      resultBody: "See how close they got.",
      steps: {
        guessed: { title: (actor) => `${actor} guessed and sent you a photo`, body: "See how close they got." },
      },
    },
    nb: {
      name: "Gjett hvor",
      turnReadyBody: "Gjett hvor bildet er tatt.",
      resultTitle: (actor) => `${actor} har gjettet`,
      resultBody: "Se hvor nær gjetningen var.",
      steps: {
        guessed: { title: (actor) => `${actor} har gjettet og sendt deg et bilde`, body: "Se hvor nær gjetningen var." },
      },
    },
  },
};

/**
 * The alert of a Live Activity push: its start, the partner's move to another game, or the turn
 * that became the viewer's. `partnerName` is what the viewer calls the partner, or null for "Your partner".
 */
export function liveActivityAlert(
  kind: GameKind,
  turn: GameTurn,
  partnerName: string | null,
  language: "en" | "nb",
): { title: string; body: string } {
  const game = GAME_PUSH_COPY[kind][language].name;
  if (language === "nb") {
    return { title: `${partnerName ?? "Partneren din"} spiller ${game}`, body: turn === "yours" ? "Det er din tur." : "Trykk for å bli med." };
  }
  return { title: `${partnerName ?? "Your partner"} is playing ${game}`, body: turn === "yours" ? "It's your turn." : "Tap to join." };
}

/** The copy of the game a push names in `payload.game_kind`, or null when it names no game. */
function gamePushCopy(payload: Record<string, unknown>, language: "en" | "nb"): GamePushCopy | null {
  const kind = payload.game_kind;
  return typeof kind === "string" && Object.hasOwn(GAME_PUSH_COPY, kind) ? GAME_PUSH_COPY[kind as GameKind][language] : null;
}

/** The copy for the push's `payload.step`, or null when the push or the game has none. */
function gamePushStep(payload: Record<string, unknown>, language: "en" | "nb") {
  const steps = gamePushCopy(payload, language)?.steps;
  const step = payload.step;
  return steps && typeof step === "string" && Object.hasOwn(steps, step) ? steps[step] : null;
}

const GAME_PUSH_KINDS: readonly string[] = ["game_turn_ready", "game_result", "game_invite", "game_turn_reminder"];

/**
 * Port of `internal.notification_actor_display_name`. What `viewerUserId`, who receives the push,
 * calls the person who caused it: their nickname for the partner when they set one, otherwise the
 * partner's own name. Returns null when the payload names nobody or the name is unusable.
 */
export async function notificationActorDisplayName(
  ctx: ReaderCtx,
  viewerUserId: string,
  payload: Record<string, unknown>,
): Promise<string | null> {
  const candidates = [payload.actor_user_id, payload.sender_user_id].map((value) =>
    value === undefined || value === null ? "" : String(value).trim(),
  );
  const actorIdText = candidates.find((value) => value !== "");
  if (!actorIdText) {
    return null;
  }
  if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(actorIdText)) {
    return null;
  }
  return await nameForViewer(ctx, viewerUserId, actorIdText.toLowerCase());
}

/** What a reaction was on, as the second line of its push: "to your story". Names no content. */
const REACTION_PUSH_TARGET: Record<string, Record<"en" | "nb", string>> = {
  story: { en: "to your story", nb: "på storyen din" },
  memory: { en: "to your memory", nb: "på minnet ditt" },
  widget_drawing: { en: "to your drawing", nb: "på tegningen din" },
  draw_and_guess_round: { en: "to your round of Draw & Guess", nb: "på runden deres i Tegn og gjett" },
  exquisite_corpse_figure: { en: "to your creature", nb: "på skapningen deres" },
  story_chain_story: { en: "to your story in Story Chain", nb: "på historien deres i Skrivestafett" },
};

const gameReminderBody = (nb: boolean) => (nb ? "Fortsett der dere slapp." : "Pick up where you left off.");

/**
 * Which of `count` wordings a daily reminder uses. `seed` is a time that moves one day per day (the
 * end of the local day, or the streak deadline), so the wording changes from one day to the next, and
 * the title, the body and every retry of one reminder agree.
 */
function dailyVariant(seed: unknown, count: number): number {
  const ms = typeof seed === "string" ? Date.parse(seed) : Number.NaN;
  return Number.isNaN(ms) ? 0 : Math.floor(ms / 86_400_000) % count;
}

/** A whole number in the reader's language, with its thousands separator (1,000 or 1 000). */
const formatCount = (value: number, nb: boolean) => value.toLocaleString(nb ? "nb-NO" : "en-US");

/** The `reminder` a date push names (`dateReminders.ts`), or null for a value this file has no copy for. */
function dateReminderKind(payload: Record<string, unknown>) {
  const reminder = payload.reminder;
  return reminder === "partner_birthday_soon" ||
    reminder === "partner_birthday_today" ||
    reminder === "own_birthday" ||
    reminder === "anniversary_soon" ||
    reminder === "milestone" ||
    reminder === "countdown" ||
    reminder === "visit_tomorrow"
    ? reminder
    : null;
}

/** A positive whole number from the payload, or 1 when it is missing. */
const payloadCount = (value: unknown) => (typeof value === "number" && Number.isInteger(value) && value > 0 ? value : 1);

const QUESTION_TIME_VARIANTS = 3;
const STREAK_VARIANTS = 3;

/** Port of `internal.notification_alert_body`. Returns null for kinds without alert copy. */
export function notificationAlertBody(
  kind: string,
  payload: Record<string, unknown>,
  locale: string | null | undefined,
): string | null {
  const language = notificationLocaleLanguage(locale);
  const nb = language === "nb";
  const step = GAME_PUSH_KINDS.includes(kind) ? gamePushStep(payload, language) : null;
  if (step) return step.body;
  switch (kind) {
    case "widget_updated":
      return nb ? "Tegnet noe til deg" : "Drew something for you";
    case "widget_photo_updated":
      return nb ? "Trykk for å se det." : "Tap to see it.";
    case "partner_answered":
      // `question_count` is how many answers the recipient can now see (lib/dailyPartnerPush.ts).
      if (typeof payload.question_count === "number" && payload.question_count > 1) {
        return nb ? "Nå kan du se svarene." : "Their answers are ready to see.";
      }
      return nb ? "Nå kan du se svaret." : "Their answer is ready to see.";
    case "daily_challenge_completed":
      return nb ? "Svar selv, så ser du svaret." : "Answer it to see what they said.";
    case "memory_created":
      return nb ? "Se det blant minnene deres." : "See it in your memories.";
    case "story_posted":
      return nb ? "Den ligger i Oss-fanen i 24 timer." : "It's in the Us tab for 24 hours.";
    case "letter_arrived":
      return nb ? "Åpne det i Oss-fanen." : "Open it in the Us tab.";
    case "letter_opened":
      return nb ? "Se det blant brevene du har sendt." : "See it in the letters you sent.";
    case "location_sharing_started":
      return nb ? "Se kartet i Oss-fanen." : "See the map in the Us tab.";
    case "missed_call":
      return nb ? "Åpne chatten for å ringe tilbake." : "Open your chat to call back.";
    case "talk_asked":
      return nb ? "Nå, om 10 minutter eller i kveld?" : "Now, in 10 minutes or tonight?";
    case "talk_answered":
      return nb ? "Dere får begge en påminnelse når det er tid." : "You'll both get a reminder when it's time.";
    case "call_plan_reminder":
      return payload.at_time === true
        ? nb ? "Nå er det tid for samtalen dere planla." : "It's time for the call you planned."
        : nb ? "Samtalen dere planla starter om 10 minutter." : "The call you planned starts in 10 minutes.";
    case "thread_message_sent":
      // Every chat push has the same shape and never names the topic, so a Flirt chat looks like any other.
      return nb ? "Sendte deg en melding" : "Sent you a message";
    case "topics_waiting":
      return nb ? "Se hva som venter i Temaer." : "See what's waiting in Topics.";
    case "reaction_added": {
      const target = typeof payload.target_kind === "string" ? REACTION_PUSH_TARGET[payload.target_kind] : undefined;
      return target?.[language] ?? (nb ? "Se hva det gjelder." : "See what it was on.");
    }
    case "game_turn_ready":
      return gamePushCopy(payload, language)?.turnReadyBody ?? gameReminderBody(nb);
    case "game_result":
      return gamePushCopy(payload, language)?.resultBody ?? gameReminderBody(nb);
    case "game_invite":
      return nb ? "Bli med når du er klar." : "Join in when you're ready.";
    case "game_turn_reminder":
      return gameReminderBody(nb);
    case "data_export_ready":
      return nb ? "Kopien din er klar til nedlasting." : "Your copy is ready to download.";
    case "partner_joined":
      return nb ? "Se deres første dag sammen." : "See your first day together.";
    case "relationship_restore":
      switch (payload.step) {
        case "requested":
          return nb ? "Si ja, eller start på nytt." : "Say yes, or start fresh.";
        case "restored":
          return nb ? "Svarene, chattene og minnene deres er tilbake." : "Your answers, chats and memories are back.";
        default:
          return nb ? "Dere starter på nytt sammen." : "You're starting fresh together.";
      }
    case "pairing_invite_reminder":
      return nb ? "Send invitasjonslenken på nytt." : "Send the invite link again.";
    case "date_reminder":
      switch (dateReminderKind(payload)) {
        case "partner_birthday_soon":
          return nb ? "Fortsatt tid til å planlegge." : "Still time to plan.";
        case "partner_birthday_today":
          return nb ? "Gratuler med dagen." : "Wish them a happy birthday.";
        case "own_birthday":
          return nb ? "Håper du får en fin dag." : "Have a great day.";
        case "anniversary_soon":
          return nb ? "Fortsatt tid til å planlegge." : "Still time to plan.";
        case "milestone":
          if (payload.route === "recap") {
            return nb ? "Se tilbake på det dere har delt." : "Look back at what you've shared.";
          }
          return nb ? "En ny milepæl sammen." : "Another milestone together.";
        case "countdown":
          return payloadCount(payload.count) > 1
            ? nb
              ? `${formatCount(payloadCount(payload.count), nb)} datoer dere har telt ned til er her.`
              : `${formatCount(payloadCount(payload.count), nb)} dates you've been counting down to are here.`
            : nb
              ? "En dato dere har telt ned til er her."
              : "A date you've been counting down to is here.";
        case "visit_tomorrow":
          return nb ? "Bare én natt igjen." : "Just one night left.";
        default:
          return null;
      }
    case "question_time_reminder":
      switch (dailyVariant(payload.expires_at, QUESTION_TIME_VARIANTS)) {
        case 1:
          return nb ? "Svar for å se hva partneren din sa." : "Answer to see what your partner said.";
        case 2:
          return nb ? "Svar når det passer." : "Answer whenever you're ready.";
        default:
          return nb ? "Svar når du har tid." : "Answer when you have a moment.";
      }
    case "streak_reminder":
      // `partner_checked_in`: the partner already did their part today (streaks.ts).
      if (payload.partner_checked_in === true) {
        return nb ? "Delta i dag for å holde rekken i gang." : "Check in today to keep your streak.";
      }
      switch (dailyVariant(payload.next_activity_deadline_at, STREAK_VARIANTS)) {
        case 1:
          return nb
            ? "Begge må delta i dag for å holde rekken."
            : "Both check in today to keep your streak.";
        case 2:
          return nb
            ? "En melding, tegning eller et svar holder rekken."
            : "A message, drawing, or answer keeps your streak.";
        default:
          return nb ? "Send en melding eller tegning for å holde rekken." : "Send a message or drawing to keep your streak.";
      }
    case "subscription_trial_reminder":
      // The queued copy. `prepareNotification` writes it again at the send (`freshBody` in pushQueue.ts).
      return subscriptionTrialReminderBody(payload, locale, false);
    case "subscription_payment_failed":
      return nb
        ? "Oppdater betalingsinformasjonen i App Store for å beholde Paeonia for dere begge."
        : "Update your payment details in the App Store to keep Paeonia for you both.";
    case "subscription_ending":
      // `own_subscription`: the recipient pays and can turn renewal back on. The partner's copy
      // names nobody and asks nothing of them.
      if (payload.own_subscription === true) {
        return nb
          ? "Slå på abonnementet igjen i App Store for å beholde det for dere begge."
          : "Turn your subscription back on in the App Store to keep it for you both.";
      }
      return nb ? "Fram til da fungerer alt som vanlig." : "Until then, everything works as usual.";
    case "subscription_running": {
      const date = longDate(payload.renews_on, nb);
      return nb
        ? `Paeonia fornyes ${date}. Du kan si opp når som helst i Innstillinger, under Abonnementer.`
        : `Paeonia renews on ${date}. You can cancel any time in Settings, under Subscriptions.`;
    }
    case "admin_case_opened":
      return nb ? "Åpne Admin i Deg-fanen for å gå gjennom den." : "Open Admin in the You tab to review it.";
    case "problem_report_replied":
      return nb ? "Trykk for å lese det." : "Tap to read it.";
    default:
      return null;
  }
}

const MONTHS = {
  en: ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"],
  nb: ["januar", "februar", "mars", "april", "mai", "juni", "juli", "august", "september", "oktober", "november", "desember"],
};

/**
 * A `YYYY-MM-DD` payload date written out, as "18 May 2027" or "18. mai 2027". The month names are
 * spelled here, so the wording does not depend on which locales the server knows.
 */
function longDate(value: unknown, nb: boolean): string {
  const [year, month, day] = parseDate(String(value));
  return nb ? `${day}. ${MONTHS.nb[month - 1]} ${year}` : `${day} ${MONTHS.en[month - 1]} ${year}`;
}

/**
 * The trial reminder body. `waitingForPartner` is whether the payer, when the push goes out, is in
 * no couple and has a pending invite, so only a payer whose partner hasn't joined yet is told so.
 */
export function subscriptionTrialReminderBody(
  payload: Record<string, unknown>,
  locale: string | null | undefined,
  waitingForPartner: boolean,
): string {
  const rawDaysLeft = payload.days_left === undefined || payload.days_left === null ? null : String(payload.days_left);
  const daysLeft = Math.max(rawDaysLeft !== null && /^[0-9]+$/.test(rawDaysLeft) ? Number(rawDaysLeft) : 2, 1);
  if (notificationLocaleLanguage(locale) === "nb") {
    const left = `${daysLeft} ${daysLeft === 1 ? "dag" : "dager"} igjen`;
    return waitingForPartner
      ? `${left}, og partneren din har ikke blitt med ennå. Se over abonnementet ditt i App Store.`
      : `${left}. Se over abonnementet ditt i App Store.`;
  }
  const left = `${daysLeft} ${daysLeft === 1 ? "day" : "days"} left`;
  return waitingForPartner
    ? `${left}, and your partner hasn't joined yet. Review your subscription in the App Store.`
    : `${left}. Review your subscription in the App Store.`;
}

/**
 * The title that tells the asker when the partner can talk (`talk:answer_talk`). A time tonight
 * reads on the asker's own clock, as the ask's row in the chat does.
 */
async function talkAnsweredTitle(
  ctx: ReaderCtx,
  recipientUserId: string,
  payload: Record<string, unknown>,
  name: string,
  nb: boolean,
): Promise<string> {
  if (payload.talk_answer === "in_10_min") return nb ? `${name} kan prate om 10 min` : `${name} can talk in 10 min`;
  const at = typeof payload.planned_for === "string" ? Date.parse(payload.planned_for) : Number.NaN;
  const timeZone = await knownMemberTimeZone(ctx, recipientUserId);
  if (Number.isNaN(at) || timeZone === null) return nb ? `${name} kan prate senere` : `${name} can talk later`;
  const time = new Intl.DateTimeFormat(nb ? "nb-NO" : "en-US", { hour: "numeric", minute: "2-digit", timeZone }).format(at);
  return nb ? `${name} kan prate klokka ${time}` : `${name} can talk at ${time}`;
}

/**
 * Port of `internal.notification_alert_title`. `recipientUserId` is who receives the push, so a name
 * in the title is what that person calls the partner (see `nameForViewer`).
 */
export async function notificationAlertTitle(
  ctx: ReaderCtx,
  recipientUserId: string,
  kind: string,
  payload: Record<string, unknown>,
  locale: string | null | undefined,
  generic = false,
): Promise<string> {
  const nb = notificationLocaleLanguage(locale) === "nb";
  const actorName = generic ? null : await notificationActorDisplayName(ctx, recipientUserId, payload);
  // `name` starts a title. `inSentence` goes later in one, so a missing name reads "your partner".
  const name = actorName ?? (nb ? "Partneren din" : "Your partner");
  const inSentence = actorName ?? (nb ? "partneren din" : "your partner");
  // For a push whose game or kind has no copy. iOS already shows the app name, so the title never repeats it.
  const fallback = nb ? `Noe nytt fra ${inSentence}` : `Something new from ${inSentence}`;
  const step = GAME_PUSH_KINDS.includes(kind) ? gamePushStep(payload, nb ? "nb" : "en") : null;
  if (step) return step.title(name);
  switch (kind) {
    case "partner_answered":
      return nb ? `${name} svarte også` : `${name} answered too`;
    case "daily_challenge_completed":
      return nb ? `${name} svarte på dagens spørsmål` : `${name} answered today's question`;
    case "memory_created":
      return nb ? `${name} la til et minne` : `${name} added a memory`;
    case "story_posted":
      return nb ? `${name} delte en story` : `${name} shared a story`;
    case "letter_arrived":
      return nb ? `${name} sendte deg et brev` : `${name} sent you a letter`;
    case "letter_opened":
      return nb ? `${name} åpnet brevet ditt` : `${name} opened your letter`;
    case "location_sharing_started":
      return nb ? `${name} begynte å dele posisjonen sin` : `${name} started sharing their location`;
    case "widget_photo_updated":
      return nb ? `${name} la et bilde på widgeten din` : `${name} put a photo on your widget`;
    case "widget_updated":
    case "thread_message_sent":
      // The notification service extension shows these as messages from the sender.
      return name;
    case "topics_waiting":
      return nb ? `Nye svar fra ${name}` : `New answers from ${name}`;
    case "missed_call":
      return nb ? `Tapt anrop fra ${name}` : `Missed call from ${name}`;
    case "talk_asked":
      return nb ? `${name} vil prate` : `${name} wants to talk`;
    case "talk_answered":
      return await talkAnsweredTitle(ctx, recipientUserId, payload, name, nb);
    case "call_plan_reminder":
      return nb ? `På tide å ringe ${inSentence}` : `Time to call ${inSentence}`;
    case "reaction_added": {
      const emoji = !generic && typeof payload.emoji === "string" ? ` ${payload.emoji}` : "";
      return nb ? `${name} reagerte${emoji}` : `${name} reacted${emoji}`;
    }
    case "game_turn_ready":
    case "game_turn_reminder": {
      const game = gamePushCopy(payload, nb ? "nb" : "en");
      if (!game) return fallback;
      return nb ? `Din tur i ${game.name}` : `Your turn in ${game.name}`;
    }
    case "game_result":
      return gamePushCopy(payload, nb ? "nb" : "en")?.resultTitle?.(name) ?? fallback;
    case "game_invite": {
      const game = gamePushCopy(payload, nb ? "nb" : "en");
      if (!game) return fallback;
      return nb ? `${name} vil spille ${game.name} med deg` : `${name} wants to play ${game.name} with you`;
    }
    case "data_export_ready":
      // Paeonia's own voice: the payload names nobody.
      return nb ? "Dataene dine er klare" : "Your data is ready";
    case "partner_joined":
      return nb ? `${name} ble med deg` : `${name} joined you`;
    case "relationship_restore":
      switch (payload.step) {
        case "requested":
          return nb ? `${name} vil hente tilbake det dere hadde` : `${name} wants to bring back what you had`;
        case "restored":
          return nb ? `${name} sa ja` : `${name} said yes`;
        default:
          return nb ? `Du og ${inSentence} er koblet sammen` : `You and ${inSentence} are paired`;
      }
    case "pairing_invite_reminder":
      // Paeonia's own voice. Nobody has joined, so there is no partner to name.
      return nb ? "Invitasjonen din venter fortsatt" : "Your invite is still waiting";
    case "date_reminder":
      return dateReminderTitle(payload, nb, name);
    case "question_time_reminder":
      // Paeonia's own voice: the payload names nobody, so no wording sounds like the partner sent it.
      switch (dailyVariant(payload.expires_at, QUESTION_TIME_VARIANTS)) {
        case 1:
          return nb ? "Spørsmålstid" : "Question time";
        case 2:
          return nb ? "Et nytt spørsmål er her" : "A new question is here";
        default:
          return nb ? "Dagens spørsmål er klart" : "Today's question is ready";
      }
    case "streak_reminder":
      // `actor_user_id` is the partner here (streaks.ts).
      if (payload.partner_checked_in === true) {
        return nb ? `${name} har vært med i dag` : `${name} checked in today`;
      }
      switch (dailyVariant(payload.next_activity_deadline_at, STREAK_VARIANTS)) {
        case 1:
          return nb ? `Send noe til ${inSentence} i dag` : `Check in with ${inSentence} today`;
        case 2:
          return nb ? `Si hei til ${inSentence}` : `Say hi to ${inSentence}`;
        default:
          return nb ? "Hold rekken i gang" : "Keep your streak going";
      }
    case "subscription_trial_reminder":
      return nb ? "Prøveperioden avsluttes snart" : "Your free trial ends soon";
    case "subscription_payment_failed":
      // Paeonia's own voice. Only the person who pays gets it.
      return nb ? "Betalingen din gikk ikke gjennom" : "Your payment didn't go through";
    case "subscription_running":
      return nb ? "Abonnementet ditt er aktivt" : "Your subscription is running";
    case "problem_report_replied":
      return nb ? "Du har fått svar på rapporten din" : "Your report has a reply";
    case "admin_case_opened":
      // Paeonia's own voice, to an admin. Never who filed it, about whom, or what it says.
      if (payload.case_kind === "correction_request") {
        return nb ? "En ny forespørsel om retting venter" : "A new correction request is waiting";
      }
      if (payload.case_kind === "problem_report") {
        return nb ? "En ny problemrapport venter" : "A new problem report is waiting";
      }
      return nb ? "En ny rapport venter" : "A new report is waiting";
    case "subscription_ending": {
      // Both partners get this title, so it never says who stopped paying.
      const days = payloadCount(payload.days_left);
      if (days === 1) return nb ? "Paeonia avsluttes snart" : "Paeonia ends soon";
      return nb ? `Paeonia avsluttes om ${days} dager` : `Paeonia ends in ${days} days`;
    }
    default:
      return fallback;
  }
}

/**
 * The title of a date push. These never name a countdown, because the words on a lock screen
 * belong to the couple. `name` is the partner the push is about, taken from `actor_user_id`.
 */
function dateReminderTitle(payload: Record<string, unknown>, nb: boolean, name: string): string {
  switch (dateReminderKind(payload)) {
    case "partner_birthday_soon":
      return nb ? `${name} har bursdag om en uke` : `${name} has a birthday in a week`;
    case "partner_birthday_today":
      return nb ? `${name} har bursdag i dag` : `${name} has a birthday today`;
    case "own_birthday":
      return nb ? "Gratulerer med dagen!" : "Happy birthday!";
    case "anniversary_soon":
      return nb ? "Dere har jubileum om en uke" : "Your anniversary is in a week";
    case "milestone":
      return milestoneTitle(payload, nb);
    case "countdown":
      return nb ? "I dag er dagen" : "Today's the day";
    case "visit_tomorrow":
      return nb ? "Dere ses i morgen" : "You see each other tomorrow";
    default:
      return nb ? "Noe å glede seg til" : "Something to look forward to";
  }
}

function milestoneTitle(payload: Record<string, unknown>, nb: boolean): string {
  const years = payloadCount(payload.years);
  const days = payloadCount(payload.days);
  switch (payload.milestone) {
    case "first_month":
      return nb ? "Én måned sammen i dag" : "One month together today";
    case "half_year":
      return nb ? "Et halvt år sammen i dag" : "Half a year together today";
    case "years":
      if (years === 1) return nb ? "Ett år sammen i dag" : "One year together today";
      return nb ? `${formatCount(years, nb)} år sammen i dag` : `${formatCount(years, nb)} years together today`;
    default:
      return nb ? `${formatCount(days, nb)} dager sammen i dag` : `${formatCount(days, nb)} days together today`;
  }
}

