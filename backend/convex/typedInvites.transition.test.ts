// Random command sequences through the relay's state machine. The service is
// the attacker in the typed invitation's threat model, so this shows only that
// an honest relay keeps its own rules; the phones must not rely on them.
import { ConvexError } from "convex/values";
import { expect, test } from "vitest";
import type { TypedRoute } from "./lib/privateInvites";
import { transition } from "./typedInvites";

type Command = Parameters<typeof transition>[1];
type Step = Command["step"];
type Sent = { command: Command; inviter: boolean };

const seed = Number(process.env.TRANSITION_SEED ?? 0x5eed_cafe);
const sequences = 20_000;

// mulberry32: small, seedable, and identical on every runtime.
function random(state: number) {
  return () => {
    state = (state + 0x6d2b79f5) | 0;
    let t = Math.imul(state ^ (state >>> 15), 1 | state);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 2 ** 32;
  };
}

const inviterDevices = ["inviter-a", "inviter-b", "inviter-c"];
const joinerDevices = ["joiner-a", "joiner-b", "joiner-c"];
const packets: Record<Step, string[]> = {
  offer: ["offer-1", "offer-2"],
  reply: ["reply-1", "reply-2"],
  confirmation: ["confirmation-1", "confirmation-2"],
  fail: ["-"],
};
const steps: Step[] = ["offer", "reply", "confirmation", "fail"];
const fields = ["offer", "reply", "confirmation"] as const;

function apply(route: TypedRoute, { command, inviter }: Sent): TypedRoute | "refused" {
  try {
    return transition(route, command, inviter);
  } catch (error) {
    if (error instanceof ConvexError && (error.data as { code?: string }).code === "42501") return "refused";
    throw error;
  }
}

/** Why the step from `before` to `after` breaks a rule, if it does. */
function broken(before: TypedRoute, sent: Sent, after: TypedRoute | "refused"): string | undefined {
  const { command, inviter } = sent;
  if (after === "refused") {
    return undefined;
  }
  if (before.failed) {
    if (after !== before) return "a fail is final: a failed route changed";
    if (command.step !== "fail") return "a fail is final: a step was accepted after the fail";
  }
  if (after.id !== before.id || after.inviter_device_id !== before.inviter_device_id) return "the route's identity changed";
  for (const field of fields) {
    // A fail closes the route and drops its packets.
    if (before[field] && !after.failed && after[field] !== before[field]) return `a packet changed: ${field}`;
  }
  if (after.reply && !after.offer) return "skipped ahead: a reply without an offer";
  if (after.confirmation && !after.reply) return "skipped ahead: a confirmation without a reply";
  if (inviter !== (command.step === "reply") && command.step !== "fail") {
    return `skipped ahead: the ${inviter ? "inviter" : "joiner"} sent ${command.step}`;
  }
  if (before.joiner_device_id && after.joiner_device_id !== before.joiner_device_id) return "the joining device changed";
  if (!before.joiner_device_id && after.offer && after.joiner_device_id !== command.device_id) {
    return "the first offer did not bind the joining device";
  }
  if (!before.joiner_device_id && after.joiner_device_id && command.step !== "offer") return "a device was bound without an offer";
  const bound = inviter ? before.inviter_device_id : before.joiner_device_id;
  if (bound && command.device_id !== bound) return `accepted ${command.step} from an unbound device`;
  if (!bound && command.step !== "offer") return `accepted ${command.step} before the joining device was bound`;
  const same = JSON.stringify(after) === JSON.stringify(before);
  if (same !== (after === before)) return "an unchanged route came back as a new value, or a change as the same value";
  return undefined;
}

test("random command sequences keep the relay's rules", () => {
  const next = random(seed);
  const pick = <T>(items: readonly T[]) => items[Math.floor(next() * items.length)];
  const counts = { transitions: 0, refused: 0, unchanged: 0, offers: 0, replies: 0, confirmations: 0, fails: 0, replays: 0 };
  for (let sequence = 0; sequence < sequences; sequence++) {
    let route: TypedRoute = { id: "route", inviter_device_id: pick(inviterDevices) };
    const sent: Sent[] = [];
    const trace: string[] = [];
    const length = 1 + Math.floor(next() * 16);
    for (let i = 0; i < length; i++) {
      let message: Sent;
      if (sent.length && next() < 0.3) {
        message = pick(sent);
        counts.replays++;
      } else {
        const inviter = next() < 0.5;
        // Mostly the role's own step, so sequences reach the end of the exchange.
        const own: Step[] = inviter ? ["reply", "reply", "reply", "fail"] : ["offer", "offer", "confirmation", "confirmation", "fail"];
        const step = pick(next() < 0.75 ? own : steps);
        message = {
          inviter,
          command: {
            couple_id: "couple", invite_id: "invite", id: "route", signature: "signature",
            device_id: (next() < 0.6 && (inviter ? route.inviter_device_id : route.joiner_device_id)) ||
              pick(inviter ? inviterDevices : joinerDevices),
            step, packet: pick(packets[step]),
          },
        };
      }
      sent.push(message);
      const snapshot = JSON.stringify(route);
      const after = apply(route, message);
      trace.push(`${message.inviter ? "inviter" : "joiner"} ${message.command.device_id} ${message.command.step} ${message.command.packet} -> ${after === "refused" ? "refused" : JSON.stringify(after)}`);
      const problem = JSON.stringify(route) === snapshot ? broken(route, message, after) : "transition changed its input";
      if (problem) {
        throw new Error(`${problem}\nseed ${seed}, sequence ${sequence}, step ${i}, starting ${JSON.stringify(route)}\n${trace.join("\n")}`);
      }
      counts.transitions++;
      if (after === "refused") {
        counts.refused++;
        continue;
      }
      if (after === route) {
        counts.unchanged++;
        continue;
      }
      if (after.failed) counts.fails++;
      else if (after.confirmation && !route.confirmation) counts.confirmations++;
      else if (after.reply && !route.reply) counts.replies++;
      else if (after.offer && !route.offer) counts.offers++;
      route = after;
    }
  }
  // Every rule had real chances to break.
  for (const [name, count] of Object.entries(counts)) expect(count, name).toBeGreaterThan(1_000);
});
