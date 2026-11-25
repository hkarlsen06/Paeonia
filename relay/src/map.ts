/**
 * Map proxy. The Us tab's map loads its style, tiles, glyphs and sprites from
 * OpenFreeMap through this route, so OpenFreeMap gets requests from Cloudflare
 * and never from a phone. Cloudflare sets `CF-Connecting-IP` on a request from a
 * Worker to another Cloudflare zone to its own address, and this file builds
 * every upstream request from the path alone, so nothing of the phone's request
 * goes upstream.
 */
export const MAP_PREFIX = "/map";
const UPSTREAM = "https://tiles.openfreemap.org";

const MINUTE = 60;
const HOUR = 60 * MINUTE;
const DAY = 24 * HOUR;

type Json = Record<string, unknown>;
type ThroughProxy = (url: unknown) => string;

/** One kind of OpenFreeMap file the app loads. A path that matches none is refused. */
interface MapResource {
  /** Matches the whole decoded upstream path. */
  path: RegExp;
  /** Checks the parts `path` captured, for limits a pattern can't say. */
  accepts?: (parts: string[]) => boolean;
  /** How long the edge cache and the phone keep the file, in seconds. */
  maxAge: number;
  /** Points the URLs inside a JSON file back at the proxy. */
  rewrite?: (document: Json, throughProxy: ThroughProxy) => Json;
}

/**
 * The deepest zoom of OpenFreeMap's planet tiles, the tile list's `maxzoom`. MapLibre draws deeper
 * zooms from these tiles and never asks for deeper ones.
 */
const MAX_TILE_ZOOM = 14;
/** The fonts OpenFreeMap's styles name in `text-font`. The dark style uses only the first. */
const FONTS = new Set(["Noto Sans Regular", "Noto Sans Bold", "Noto Sans Italic"]);
/** A glyph file covers 256 code points, and Unicode's basic plane ends at 65535. */
const GLYPH_RANGE = 256;
const LAST_GLYPH = 65_535;

/** A tile inside the world at a zoom OpenFreeMap has. */
function isTile([zoom, x, y]: string[]): boolean {
  const z = Number(zoom);
  return z <= MAX_TILE_ZOOM && Number(x) < 2 ** z && Number(y) < 2 ** z;
}

/** Up to three of `FONTS`, each once, and one whole glyph range. */
function isGlyphFile([stack, first, last]: string[]): boolean {
  const fonts = stack.split(",");
  const start = Number(first);
  return (
    fonts.length <= FONTS.size &&
    new Set(fonts).size === fonts.length &&
    fonts.every((font) => FONTS.has(font)) &&
    start % GLYPH_RANGE === 0 &&
    Number(last) === start + GLYPH_RANGE - 1 &&
    Number(last) <= LAST_GLYPH
  );
}

const RESOURCES: MapResource[] = [
  { path: /^\/styles\/dark$/, maxAge: HOUR, rewrite: rewriteStyle },
  // The tile list names the current planet build. It is short-lived so a new build
  // shows soon, and so the app's check of the map reaches OpenFreeMap during an outage.
  // OpenFreeMap's style can name its `backup_planet` tile set in place of `planet`.
  { path: /^\/(?:backup_)?planet$/, maxAge: 10 * MINUTE, rewrite: rewriteTiles },
  // A tile's path holds its planet build, such as `20261115_080022_pt`, and a sprite's path holds a
  // hash, so neither changes.
  { path: /^\/(?:backup_)?planet\/\d{8}_\d{6}_pt\/(\d{1,2})\/(\d{1,5})\/(\d{1,5})\.pbf$/, accepts: isTile, maxAge: 30 * DAY },
  { path: /^\/sprites\/[\w-]+\/[\w-]+(@2x)?\.(json|png)$/, maxAge: 30 * DAY },
  { path: /^\/fonts\/([\w ,]+)\/(\d{1,5})-(\d{1,5})\.pbf$/, accepts: isGlyphFile, maxAge: 7 * DAY },
];

/**
 * How long a 404 from OpenFreeMap is kept. A path the allowlist lets through and OpenFreeMap does
 * not have, such as a tile of an old build, would otherwise reach OpenFreeMap on every request.
 */
const NOT_FOUND_MAX_AGE = 5 * MINUTE;

const TILE_SOURCE_TYPES = new Set(["vector", "raster", "raster-dem"]);

export interface MapProxyRuntime {
  fetch(url: string, init: { redirect: "manual" }): Promise<Response>;
  cache: { match(request: Request): Promise<Response | undefined>; put(request: Request, response: Response): Promise<void> };
  waitUntil(promise: Promise<unknown>): void;
  /** False when this caller has asked too often. The map shares the Worker's request quota with the canvas and calls. */
  allow(): Promise<boolean>;
}

export async function proxyMap(request: Request, runtime: MapProxyRuntime): Promise<Response> {
  if (request.method !== "GET") return new Response("Method not allowed", { status: 405, headers: { Allow: "GET" } });
  if (!(await runtime.allow())) return new Response("Too many requests", { status: 429, headers: { "Retry-After": "60" } });
  const url = new URL(request.url);
  const target = upstreamTarget(url.pathname);
  if (!target) return new Response("Not found", { status: 404 });
  const { resource, path } = target;
  const proxy = url.origin + MAP_PREFIX;
  // The key has no query string and no headers, so a caller can't fill the cache with copies.
  const cacheKey = new Request(proxy + path);
  const cached = await runtime.cache.match(cacheKey);
  if (cached) return cached;

  let upstream: Response;
  try {
    upstream = await runtime.fetch(UPSTREAM + path, { redirect: "manual" });
  } catch {
    return unavailable("The map server could not be reached");
  }
  // A redirect would send the phone to its target directly.
  if (upstream.status >= 300 && upstream.status < 400) return unavailable("The map server answered with a redirect");
  const headers = new Headers({ "X-Content-Type-Options": "nosniff" });
  const contentType = upstream.headers.get("Content-Type");
  if (contentType) headers.set("Content-Type", contentType);
  if (upstream.status === 404) {
    headers.set("Cache-Control", `public, max-age=${NOT_FOUND_MAX_AGE}`);
    const response = new Response(upstream.body, { status: 404, headers });
    runtime.waitUntil(runtime.cache.put(cacheKey, response.clone()));
    return response;
  }
  if (!upstream.ok) {
    headers.set("Cache-Control", "no-store");
    return new Response(upstream.body, { status: upstream.status, headers });
  }

  let body: BodyInit | null = upstream.body;
  if (resource.rewrite) {
    try {
      body = JSON.stringify(resource.rewrite(await upstream.json(), (inner) => throughProxy(inner, proxy)));
    } catch {
      return unavailable("The map server sent a file the proxy does not understand");
    }
  }
  headers.set("Cache-Control", `public, max-age=${resource.maxAge}`);
  const response = new Response(body, { status: upstream.status, headers });
  runtime.waitUntil(runtime.cache.put(cacheKey, response.clone()));
  return response;
}

function upstreamTarget(pathname: string): { resource: MapResource; path: string } | null {
  if (!pathname.startsWith(`${MAP_PREFIX}/`)) return null;
  let decoded: string;
  try {
    decoded = decodeURIComponent(pathname.slice(MAP_PREFIX.length));
  } catch {
    return null;
  }
  const resource = RESOURCES.find((candidate) => {
    const match = candidate.path.exec(decoded);
    return match !== null && (candidate.accepts?.(match.slice(1)) ?? true);
  });
  return resource ? { resource, path: encodeURI(decoded) } : null;
}

/**
 * What the rate limiter counts a caller by: an IPv4 address, or the /64 network of an IPv6 address,
 * because one phone line or home gets a whole /64 and can pick a new address for every request.
 */
export function limiterKey(address: string | null): string {
  if (address === null) return "unknown";
  // An IPv4 address, also when written inside IPv6 as `::ffff:192.0.2.1`.
  if (!address.includes(":") || address.includes(".")) return address;
  const [head, tail = ""] = address.toLowerCase().split("::");
  const front = head === "" ? [] : head.split(":");
  const back = tail === "" ? [] : tail.split(":");
  const groups = address.includes("::") ? [...front, ...new Array(Math.max(0, 8 - front.length - back.length)).fill("0"), ...back] : front;
  return `${groups.slice(0, 4).map((group) => Number.parseInt(group, 16).toString(16)).join(":")}::/64`;
}

function unavailable(message: string): Response {
  return new Response(message, { status: 502, headers: { "Cache-Control": "no-store" } });
}

/** Throws for a URL on any other host, so the phone is never handed one. */
function throughProxy(url: unknown, proxy: string): string {
  if (typeof url !== "string" || !url.startsWith(`${UPSTREAM}/`)) throw new Error("Not an OpenFreeMap URL");
  return proxy + url.slice(UPSTREAM.length);
}

function rewriteStyle(style: Json, throughProxy: ThroughProxy): Json {
  const sources = Object.entries(style.sources as Record<string, Json>).map(([name, source]) => {
    // Other kinds of source keep their URLs in fields this file does not rewrite.
    if (!TILE_SOURCE_TYPES.has(source.type as string)) throw new Error("Not a tile source");
    return [name, rewriteTiles(source, throughProxy)];
  });
  return {
    ...style,
    sources: Object.fromEntries(sources),
    sprite: throughProxy(style.sprite),
    glyphs: throughProxy(style.glyphs),
  };
}

/** A tile source in a style and a tile list have the same two URL fields. */
function rewriteTiles(source: Json, throughProxy: ThroughProxy): Json {
  return {
    ...source,
    ...("url" in source && { url: throughProxy(source.url) }),
    ...("tiles" in source && { tiles: (source.tiles as unknown[]).map(throughProxy) }),
  };
}
