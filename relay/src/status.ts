/**
 * The app's status, `GET /status`. The operator sets it with `scripts/app-status`, which writes the
 * Worker secret `APP_STATUS`. The app asks the relay because the relay runs apart from the backend,
 * so a minimum build and a maintenance notice still reach the app while the backend is down.
 *
 * Builds up to 1.0.2 obey `minimum_build` and `maintenance` as they stand here. Later builds obey
 * only `signed`, the same status signed with the operator's key (`SignedAppStatus` in the app), which
 * is not in Cloudflare. So whoever can answer for this address cannot write a status for them. They
 * can keep one from a phone, or serve an older one the operator signed to a phone that has not obeyed
 * a newer one. The Worker passes `signed` on unread.
 */
export const STATUS_PATH = "/status";

export interface AppStatus {
  /** Builds below this one must update. A CFBundleVersion such as `20261206.1934`. */
  minimum_build?: string;
  /** Shown instead of the app. Wins over the update screen. */
  maintenance?: { en: string; nb: string };
  /** `<base64url of the status JSON>.<base64url of its 64-byte signature>`, from `scripts/app-status`. */
  signed?: string;
}

const BUILD = /^\d+(\.\d+)*$/;
const SIGNED = /^[A-Za-z0-9_-]{1,8192}\.[A-Za-z0-9_-]{86}$/;

function isNonEmptyText(value: unknown): value is string {
  return typeof value === "string" && value.trim() !== "";
}

/** The status in the secret's JSON text. Each key is kept or dropped on its own, and anything unreadable is open. */
export function parseStatus(text: string | undefined): AppStatus {
  let value: unknown;
  try {
    value = JSON.parse(text ?? "");
  } catch {
    return {};
  }
  if (typeof value !== "object" || value === null || Array.isArray(value)) return {};
  const { minimum_build: build, maintenance, signed } = value as Record<string, unknown>;
  const texts = typeof maintenance === "object" && maintenance !== null ? (maintenance as Record<string, unknown>) : {};
  return {
    ...(typeof build === "string" && BUILD.test(build) && { minimum_build: build }),
    ...(isNonEmptyText(texts.en) && isNonEmptyText(texts.nb) && { maintenance: { en: texts.en, nb: texts.nb } }),
    ...(typeof signed === "string" && SIGNED.test(signed) && { signed }),
  };
}

export function statusResponse(request: Request, secret: string | undefined): Response {
  if (request.method !== "GET") return new Response("Method not allowed", { status: 405, headers: { Allow: "GET" } });
  return new Response(JSON.stringify(parseStatus(secret)), {
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store" },
  });
}
