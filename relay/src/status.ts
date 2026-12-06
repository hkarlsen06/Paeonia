/**
 * The app's status, `GET /status`. The operator sets it with `scripts/app-status`, which writes the
 * Worker secret `APP_STATUS`. The app asks the relay because the relay runs apart from the backend,
 * so a minimum build and a maintenance notice still reach the app while the backend is down.
 */
export const STATUS_PATH = "/status";

export interface AppStatus {
  /** Builds below this one must update. A CFBundleVersion such as `20261206.1934`. */
  minimum_build?: string;
  /** Shown instead of the app. Wins over the update screen. */
  maintenance?: { en: string; nb: string };
}

const BUILD = /^\d+(\.\d+)*$/;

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
  const { minimum_build: build, maintenance } = value as Record<string, unknown>;
  const texts = typeof maintenance === "object" && maintenance !== null ? (maintenance as Record<string, unknown>) : {};
  return {
    ...(typeof build === "string" && BUILD.test(build) && { minimum_build: build }),
    ...(isNonEmptyText(texts.en) && isNonEmptyText(texts.nb) && { maintenance: { en: texts.en, nb: texts.nb } }),
  };
}

export function statusResponse(request: Request, secret: string | undefined): Response {
  if (request.method !== "GET") return new Response("Method not allowed", { status: 405, headers: { Allow: "GET" } });
  return new Response(JSON.stringify(parseStatus(secret)), {
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store" },
  });
}
