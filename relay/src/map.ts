/**
 * Map proxy. The Us tab's map loads its style, tiles, glyphs and sprites from
 * OpenFreeMap through this route, so OpenFreeMap gets requests from Cloudflare
 * and never from a phone. Cloudflare sets `CF-Connecting-IP` on a request from a
 * Worker to another Cloudflare zone to its own address, and this file builds
 * every upstream request from the path alone, so nothing of the phone's request
 * goes upstream.
 *
 * Tiles carry a build and sprites a hash in their path, and OpenFreeMap answers a tile under any
 * build name, so without a check every invented name would be one more request to it and one more
 * copy in the cache. The tile list names the build and the style names the sprite (`namedBy`), and
 * the proxy answers a tile or a sprite under any other name with the one they name. A phone that
 * still holds last week's tile list or style keeps its map that way. While the proxy can't read
 * the tile list or the style, it asks OpenFreeMap for the name the phone sent, so the check gives
 * way before the map does.
 *
 * Every answer has a type this file chose and never OpenFreeMap's, with `nosniff` and a policy that
 * runs nothing, so a browser pointed at the proxy never shows a page under the relay's name.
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
  /** The `Content-Type` of the answer. OpenFreeMap's own header is not passed on. */
  type: string;
  /** Points the URLs inside a JSON file back at the proxy. */
  rewrite?: (document: Json, throughProxy: ThroughProxy) => Json;
  /** The JSON file that names files of this kind, for a kind whose path holds a name OpenFreeMap chose. */
  namedBy?: {
    resource: MapResource;
    /** The path of that file, from the parts `path` captured. */
    path: (parts: string[]) => string;
    /**
     * The path of the same file under the name that file gives, as the proxy serves it at `proxy`,
     * or null when this can't read a name in it.
     */
    published: (parts: string[], document: Json, proxy: string) => string | null;
  };
}

const JSON_TYPE = "application/json";
const TEXT_TYPE = "text/plain; charset=utf-8";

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
function isTile([, , zoom, x, y]: string[]): boolean {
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

const STYLE: MapResource = { path: /^\/styles\/dark$/, maxAge: HOUR, type: JSON_TYPE, rewrite: rewriteStyle };
// The tile list names the current planet build. It is short-lived so a new build
// shows soon, and so the app's check of the map reaches OpenFreeMap during an outage.
// OpenFreeMap's style can name its `backup_planet` tile set in place of `planet`.
const TILE_LIST: MapResource = { path: /^\/(?:backup_)?planet$/, maxAge: 10 * MINUTE, type: JSON_TYPE, rewrite: rewriteTiles };
/** The tile URL in a tile list: the tile set and its build, such as `20261115_080022_pt`. */
const TILE_URL = /\/((?:backup_)?planet)\/(\d{8}_\d{6}_pt)\/\{z\}\/\{x\}\/\{y\}\.pbf$/;
const SPRITE_NAMED_BY_STYLE = { resource: STYLE, path: () => "/styles/dark", published: spriteOfStyle };
// Written the one way MapLibre writes a number, so `03` and `3` are not two names for one file.
const NUMBER = String.raw`(0|[1-9]\d{0,4})`;

const RESOURCES: MapResource[] = [
  STYLE,
  TILE_LIST,
  // A tile's path holds its planet build and a sprite's path holds a hash, so neither file changes.
  {
    path: new RegExp(String.raw`^/((?:backup_)?planet)/(\d{8}_\d{6}_pt)/${NUMBER}/${NUMBER}/${NUMBER}\.pbf$`),
    accepts: isTile,
    maxAge: 30 * DAY,
    // OpenFreeMap says `application/vnd.mapbox-vector-tile`, which Cloudflare sends uncompressed. A tile
    // is protobuf, and Cloudflare compresses this type. MapLibre reads a tile without looking at its type.
    type: "application/x-protobuf",
    namedBy: { resource: TILE_LIST, path: ([tileSet]) => `/${tileSet}`, published: tileOfCurrentBuild },
  },
  { path: /^\/sprites\/[\w-]{1,64}\/[\w-]{1,64}((?:@2x)?\.json)$/, maxAge: 30 * DAY, type: JSON_TYPE, namedBy: SPRITE_NAMED_BY_STYLE },
  { path: /^\/sprites\/[\w-]{1,64}\/[\w-]{1,64}((?:@2x)?\.png)$/, maxAge: 30 * DAY, type: "image/png", namedBy: SPRITE_NAMED_BY_STYLE },
  { path: new RegExp(String.raw`^/fonts/([\w ,]+)/${NUMBER}-${NUMBER}\.pbf$`), accepts: isGlyphFile, maxAge: 7 * DAY, type: "application/x-protobuf" },
];

/**
 * The same tile in the tile set and build the tile list names. A phone holds its tile list for as
 * long as the map is open, so after a new build it still asks for the last one, and a tile of
 * either looks the same to it.
 */
function tileOfCurrentBuild([, , zoom, x, y]: string[], list: Json): string | null {
  const first = Array.isArray(list.tiles) ? list.tiles[0] : undefined;
  const named = typeof first === "string" ? TILE_URL.exec(first) : null;
  return named && `/${named[1]}/${named[2]}/${zoom}/${x}/${y}.pbf`;
}

/** The same file of the sprite the style names, such as `/sprites/ofm_f384/ofm@2x.png`. */
function spriteOfStyle([file]: string[], style: Json, proxy: string): string | null {
  // `rewriteStyle` keeps only a style whose sprite is one URL through the proxy.
  return typeof style.sprite === "string" && style.sprite.startsWith(`${proxy}/`) ? style.sprite.slice(proxy.length) + file : null;
}

/**
 * How long a 404 from OpenFreeMap is kept. A path the allowlist lets through and OpenFreeMap does
 * not have would otherwise reach OpenFreeMap on every request.
 */
const NOT_FOUND_MAX_AGE = 5 * MINUTE;
/**
 * How long a phone keeps a file it asked for under another name than the current one. The proxy's
 * copy of the tile list can be ten minutes behind the phone's, and then the phone's newer name gets
 * the older tile, which it must not keep for a month.
 */
const OTHER_NAME_MAX_AGE = 10 * MINUTE;

const TILE_SOURCE_TYPES = new Set(["vector", "raster", "raster-dem"]);

export interface MapProxyRuntime {
  fetch(url: string, init: { redirect: "manual" }): Promise<Response>;
  cache: { match(request: Request): Promise<Response | undefined>; put(request: Request, response: Response): Promise<void> };
  waitUntil(promise: Promise<unknown>): void;
  /** False when this caller has asked too often. The map shares the Worker's request quota with the canvas and calls. */
  allow(): Promise<boolean>;
}

export async function proxyMap(request: Request, runtime: MapProxyRuntime): Promise<Response> {
  if (request.method !== "GET") return refusal(405, "Method not allowed", { Allow: "GET" });
  if (!(await runtime.allow())) return refusal(429, "Too many requests", { "Retry-After": "60" });
  const url = new URL(request.url);
  const target = upstreamTarget(url.pathname);
  if (!target) return refusal(404, "Not found");
  const proxy = url.origin + MAP_PREFIX;
  const cached = await runtime.cache.match(cacheKey(proxy, target.path));
  if (cached) return cached;
  const path = await publishedPath(target, proxy, runtime);
  if (path === target.path) return fetchAndKeep(target.resource, path, proxy, runtime);
  const current = (await runtime.cache.match(cacheKey(proxy, path))) ?? (await fetchAndKeep(target.resource, path, proxy, runtime));
  if (current.status !== 200) return current;
  return new Response(current.body, { headers: answerHeaders(target.resource.type, `public, max-age=${OTHER_NAME_MAX_AGE}`) });
}

/** The key has no query string and no headers, so a caller can't fill the cache with copies. */
function cacheKey(proxy: string, path: string): Request {
  return new Request(proxy + path);
}

/**
 * The path to ask OpenFreeMap for: the phone's own, or for a kind another file names, the same file
 * under the name that file gives (`namedBy`). When that file can't be read, or names something that
 * is not a file of this kind, the phone's path stands, so the map keeps loading through a fault in
 * the check.
 */
async function publishedPath(target: MapTarget, proxy: string, runtime: MapProxyRuntime): Promise<string> {
  const { namedBy } = target.resource;
  if (!namedBy) return target.path;
  const namingPath = namedBy.path(target.parts);
  try {
    const naming = (await runtime.cache.match(cacheKey(proxy, namingPath))) ?? (await fetchAndKeep(namedBy.resource, namingPath, proxy, runtime));
    if (naming.status !== 200) return target.path;
    const named = namedBy.published(target.parts, (await naming.json()) as Json, proxy);
    return named !== null && target.resource.path.test(named) ? named : target.path;
  } catch {
    return target.path;
  }
}

/** Asks OpenFreeMap for `path` and keeps the answer in the edge cache under the same path. */
async function fetchAndKeep(resource: MapResource, path: string, proxy: string, runtime: MapProxyRuntime): Promise<Response> {
  let upstream: Response;
  try {
    upstream = await runtime.fetch(UPSTREAM + path, { redirect: "manual" });
  } catch {
    return unavailable("The map server could not be reached");
  }
  // A redirect would send the phone to its target directly.
  if (upstream.status >= 300 && upstream.status < 400) return unavailable("The map server answered with a redirect");
  if (!upstream.ok) {
    // OpenFreeMap's error pages are HTML, so the status comes back with the proxy's own words.
    void upstream.body?.cancel().catch(() => undefined);
    if (upstream.status !== 404) return refusal(upstream.status, "The map server answered with an error");
    const response = new Response("Not found", { status: 404, headers: answerHeaders(TEXT_TYPE, `public, max-age=${NOT_FOUND_MAX_AGE}`) });
    runtime.waitUntil(runtime.cache.put(cacheKey(proxy, path), response.clone()));
    return response;
  }

  let body: BodyInit | null = upstream.body;
  if (resource.rewrite) {
    try {
      body = JSON.stringify(resource.rewrite(await upstream.json(), (inner) => throughProxy(inner, proxy)));
    } catch {
      return unavailable("The map server sent a file the proxy does not understand");
    }
  }
  const response = new Response(body, { status: upstream.status, headers: answerHeaders(resource.type, `public, max-age=${resource.maxAge}`) });
  runtime.waitUntil(runtime.cache.put(cacheKey(proxy, path), response.clone()));
  return response;
}

function answerHeaders(type: string, cacheControl: string): Headers {
  return new Headers({
    "Content-Type": type,
    "Cache-Control": cacheControl,
    "X-Content-Type-Options": "nosniff",
    "Content-Security-Policy": "sandbox; default-src 'none'",
  });
}

type MapTarget = { resource: MapResource; path: string; parts: string[] };

function upstreamTarget(pathname: string): MapTarget | null {
  if (!pathname.startsWith(`${MAP_PREFIX}/`)) return null;
  let decoded: string;
  try {
    decoded = decodeURIComponent(pathname.slice(MAP_PREFIX.length));
  } catch {
    return null;
  }
  for (const resource of RESOURCES) {
    const parts = resource.path.exec(decoded)?.slice(1);
    if (parts !== undefined && (resource.accepts?.(parts) ?? true)) return { resource, path: encodeURI(decoded), parts };
  }
  return null;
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
  return refusal(502, message);
}

/** An answer in the proxy's own words that nothing keeps. */
function refusal(status: number, message: string, more: Record<string, string> = {}): Response {
  const headers = answerHeaders(TEXT_TYPE, "no-store");
  for (const [name, value] of Object.entries(more)) headers.set(name, value);
  return new Response(message, { status, headers });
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
