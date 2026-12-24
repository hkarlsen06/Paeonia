import assert from "node:assert/strict";
import { test } from "node:test";
import { limiterKey, proxyMap } from "./map.ts";

const proxy = "https://relay.paeonia.no/map";
const upstream = "https://tiles.openfreemap.org";

const style = {
  version: 8,
  sources: {
    ne2_shaded: { type: "raster", maxzoom: 6, tiles: [`${upstream}/natural_earth/ne2sr/{z}/{x}/{y}.png`] },
    openmaptiles: { type: "vector", url: `${upstream}/planet` },
  },
  sprite: `${upstream}/sprites/ofm_f384/ofm`,
  glyphs: `${upstream}/fonts/{fontstack}/{range}.pbf`,
  layers: [{ id: "water", type: "fill", source: "openmaptiles" }],
};

const tileList = {
  tilejson: "3.0.0",
  tiles: [`${upstream}/planet/20261115_080022_pt/{z}/{x}/{y}.pbf`],
  attribution: '<a href="https://openfreemap.org">OpenFreeMap</a>',
};

// OpenFreeMap builds its backup set at another time, so the two lists name different builds.
const backupTileList = { ...tileList, tiles: [`${upstream}/backup_planet/20261114_090000_pt/{z}/{x}/{y}.pbf`] };

function json(body: unknown): Response {
  return new Response(JSON.stringify(body), { headers: { "Content-Type": "application/json", "Set-Cookie": "id=1" } });
}

/** OpenFreeMap's style and tile lists, and `file` for every other path. */
function openFreeMap(file: (url: string) => Response): (url: string) => Response {
  return (url) => {
    if (url === `${upstream}/styles/dark`) return json(style);
    if (url === `${upstream}/planet`) return json(tileList);
    if (url === `${upstream}/backup_planet`) return json(backupTileList);
    return file(url);
  };
}

/** The headers that keep a browser from showing an answer as a page under the relay's name. */
function ownHeaders(response: Response): (string | null)[] {
  return ["Cache-Control", "Content-Type", "X-Content-Type-Options", "Content-Security-Policy"].map((name) => response.headers.get(name));
}

/** A proxy in front of a fake OpenFreeMap that answers every path with `answer`. */
function setUp(answer: (url: string) => Response | Promise<Response>, allowed = true) {
  const upstreamRequests: Request[] = [];
  const cached = new Map<string, Response>();
  const pending: Promise<unknown>[] = [];
  const runtime = {
    fetch: async (url: string, init: RequestInit) => {
      upstreamRequests.push(new Request(url, init));
      return answer(url);
    },
    cache: {
      match: async (request: Request) => cached.get(request.url)?.clone(),
      put: async (request: Request, response: Response) => void cached.set(request.url, response),
    },
    waitUntil: (promise: Promise<unknown>) => void pending.push(promise),
    allow: async () => allowed,
  };
  return {
    upstreamRequests,
    cached,
    async get(path: string, init?: RequestInit): Promise<Response> {
      const response = await proxyMap(new Request(proxy + path, init), runtime);
      await Promise.all(pending);
      return response;
    },
  };
}

test("the style's URLs all point back at the proxy", async () => {
  const map = setUp(() => json(style));
  const response = await map.get("/styles/dark");
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), {
    ...style,
    sources: {
      ne2_shaded: { type: "raster", maxzoom: 6, tiles: [`${proxy}/natural_earth/ne2sr/{z}/{x}/{y}.png`] },
      openmaptiles: { type: "vector", url: `${proxy}/planet` },
    },
    sprite: `${proxy}/sprites/ofm_f384/ofm`,
    glyphs: `${proxy}/fonts/{fontstack}/{range}.pbf`,
  });
  assert.equal(map.upstreamRequests[0].url, `${upstream}/styles/dark`);
});

test("the tile list's tile URLs point back at the proxy", async () => {
  const map = setUp(() => json(tileList));
  const response = await map.get("/planet");
  assert.deepEqual(await response.json(), { ...tileList, tiles: [`${proxy}/planet/20261115_080022_pt/{z}/{x}/{y}.pbf`] });
});

test("a rewritten style follows the origin the phone asked", async () => {
  const local = await proxyMap(new Request("http://localhost:8787/map/styles/dark"), {
    fetch: async () => json(style),
    cache: { match: async () => undefined, put: async () => {} },
    waitUntil: () => {},
    allow: async () => true,
  });
  assert.equal((await local.json()).glyphs, "http://localhost:8787/map/fonts/{fontstack}/{range}.pbf");
});

test("tiles, glyphs and sprites come back with OpenFreeMap's bytes and the proxy's own type", async () => {
  const bytes = new Uint8Array([0x1f, 0x8b, 0, 255, 7]);
  const tile = "application/vnd.mapbox-vector-tile";
  const paths: Record<string, string> = {
    "/planet/20261115_080022_pt/14/8712/4747.pbf": tile,
    "/planet/20261115_080022_pt/0/0/0.pbf": tile,
    "/planet/20261115_080022_pt/14/16383/16383.pbf": tile,
    "/backup_planet/20261114_090000_pt/14/8712/4747.pbf": tile,
    "/fonts/Noto%20Sans%20Regular/65280-65535.pbf": "application/x-protobuf",
    "/fonts/Noto%20Sans%20Regular/0-255.pbf": "application/x-protobuf",
    "/fonts/Noto%20Sans%20Regular,Noto%20Sans%20Bold/65280-65535.pbf": "application/x-protobuf",
    "/sprites/ofm_f384/ofm.json": "application/json",
    "/sprites/ofm_f384/ofm@2x.png": "image/png",
  };
  for (const [path, type] of Object.entries(paths)) {
    // Whatever type OpenFreeMap names, a page included, the answer has the type of its kind.
    const map = setUp(openFreeMap(() => new Response(bytes, { headers: { "Content-Type": "text/html" } })));
    const response = await map.get(path);
    assert.equal(response.status, 200, path);
    assert.deepEqual(new Uint8Array(await response.arrayBuffer()), bytes, path);
    assert.equal(response.headers.get("Content-Type"), type, path);
    assert.equal(response.headers.get("X-Content-Type-Options"), "nosniff", path);
    assert.equal(map.upstreamRequests.at(-1)!.url, upstream + path, path);
  }
});

test("OpenFreeMap is asked only for the build its tile list names and the sprite its style names", async () => {
  const tiles = setUp(openFreeMap((url) => new Response(url)));
  // Last week's build on a phone with an old tile list, and an invented build.
  for (const build of ["20261108_080022_pt", "20990101_000000_pt"]) {
    const response = await tiles.get(`/planet/${build}/3/4/5.pbf`);
    assert.equal(response.status, 200, build);
    assert.equal(await response.text(), `${upstream}/planet/20261115_080022_pt/3/4/5.pbf`, build);
    assert.equal(response.headers.get("Content-Type"), "application/vnd.mapbox-vector-tile", build);
    // The phone asked under a name that may be newer than the proxy's tile list, so it keeps the answer for a short time.
    assert.equal(response.headers.get("Cache-Control"), "public, max-age=600", build);
  }
  assert.equal((await tiles.get("/planet/20261115_080022_pt/3/4/5.pbf")).headers.get("Cache-Control"), "public, max-age=2592000");
  // Each tile set has its own list, and the planet's build is not a build of the backup set.
  assert.equal(await (await tiles.get("/backup_planet/20261115_080022_pt/3/4/5.pbf")).text(), `${upstream}/backup_planet/20261114_090000_pt/3/4/5.pbf`);
  const current = [`/planet`, `/planet/20261115_080022_pt/3/4/5.pbf`, `/backup_planet`, `/backup_planet/20261114_090000_pt/3/4/5.pbf`];
  assert.deepEqual(tiles.upstreamRequests.map((request) => request.url), current.map((path) => upstream + path));
  assert.deepEqual([...tiles.cached.keys()], current.map((path) => proxy + path));

  // A phone with an older style asks for the sprite that style named, and gets the same file of the current one.
  const sprites = setUp(openFreeMap((url) => new Response(url)));
  const asked = { "/sprites/ofm_a001/ofm.json": "/sprites/ofm_f384/ofm.json", "/sprites/made_up/other@2x.png": "/sprites/ofm_f384/ofm@2x.png", "/sprites/ofm_f384x/ofm@2x.png": "/sprites/ofm_f384/ofm@2x.png" };
  for (const [path, named] of Object.entries(asked)) {
    const response = await sprites.get(path);
    assert.equal(await response.text(), upstream + named, path);
    assert.equal(response.headers.get("Cache-Control"), "public, max-age=600", path);
  }
  const files = ["/styles/dark", "/sprites/ofm_f384/ofm.json", "/sprites/ofm_f384/ofm@2x.png"];
  assert.deepEqual(sprites.upstreamRequests.map((request) => request.url), files.map((path) => upstream + path));
  assert.deepEqual([...sprites.cached.keys()], files.map((path) => proxy + path));
});

test("a tile or a sprite still loads while the file that names it can't be read", async () => {
  const unreadable = [
    new Response("down", { status: 503 }),
    new Response("gone", { status: 404 }),
    new Response("<html>"),
    json({ tiles: [] }),
    json({}),
    // Names that are not a tile or a sprite, which the proxy does not ask OpenFreeMap for.
    json({ ...style, sprite: `${upstream}/styles/liberty?`, tiles: [`${upstream}/planet/latest/{z}/{x}/{y}.pbf`] }),
  ];
  for (const naming of unreadable) {
    const map = setUp((url) => (/\.(pbf|png)$/.test(url) ? new Response("file") : naming.clone()));
    for (const path of ["/planet/20261108_080022_pt/3/4/5.pbf", "/sprites/any_name/ofm.png"]) {
      assert.equal((await map.get(path)).status, 200, path);
      assert.equal(map.upstreamRequests.at(-1)!.url, upstream + path, path);
    }
  }
});

test("nothing from the phone's request goes upstream", async () => {
  const map = setUp(() => json(style));
  await map.get("/styles/dark?user=42", {
    headers: {
      Cookie: "session=abc",
      Authorization: "Bearer ticket",
      "User-Agent": "Paeonia/1.0 iPhone",
      "X-Forwarded-For": "203.0.113.7",
      "CF-Connecting-IP": "203.0.113.7",
      "X-Real-IP": "203.0.113.7",
      "Accept-Language": "nb-NO",
      Referer: "https://paeonia.no/",
    },
  });
  const [sent] = map.upstreamRequests;
  assert.equal(sent.url, `${upstream}/styles/dark`);
  assert.deepEqual([...sent.headers], []);
  assert.equal(sent.method, "GET");
  assert.equal(sent.body, null);
});

test("OpenFreeMap's own headers stay behind", async () => {
  const map = setUp(() => json(style));
  const response = await map.get("/styles/dark");
  assert.deepEqual(
    [...response.headers.keys()].sort(),
    ["cache-control", "content-security-policy", "content-type", "x-content-type-options"],
  );
});

test("an answer is cached for as long as its kind allows", async () => {
  const lifetimes: Record<string, [Response, string]> = {
    "/styles/dark": [json(style), "public, max-age=3600"],
    "/planet": [json(tileList), "public, max-age=600"],
    "/backup_planet": [json(tileList), "public, max-age=600"],
    "/planet/20261115_080022_pt/0/0/0.pbf": [new Response("tile"), "public, max-age=2592000"],
    "/sprites/ofm_f384/ofm.png": [new Response("sprite"), "public, max-age=2592000"],
    "/fonts/Noto%20Sans%20Regular/0-255.pbf": [new Response("glyphs"), "public, max-age=604800"],
  };
  for (const [path, [answer, cacheControl]] of Object.entries(lifetimes)) {
    const map = setUp(openFreeMap(() => answer.clone()));
    const first = await map.get(path);
    assert.equal(first.headers.get("Cache-Control"), cacheControl, path);
    const asked = map.upstreamRequests.length;
    const second = await map.get(`${path}?cache-buster=1`);
    assert.equal(map.upstreamRequests.length, asked, path);
    assert.equal(await second.text(), await first.text(), path);
  }
});

test("refuses every path that is not on the allowlist, without asking OpenFreeMap", async () => {
  const map = setUp(() => json(style));
  const refused = [
    "",
    "/",
    "/styles/liberty",
    "/styles/dark/",
    "/styles/dark/extra",
    "/natural_earth/ne2sr/0/0/0.png",
    "/planet/20261115_080022_pt/0/0/0.png",
    "/planet/20261115_080022_pt/0/0.pbf",
    "/planet/../styles/secret/0/0/0.pbf",
    "/planet/v%2F..%2F..%2Fother/0/0/0.pbf",
    "/fonts/a%2F..%2Fb/0-255.pbf",
    "/fonts/Noto%20Sans%20Regular/0-255.pbf%3Fx",
    "/fonts/%E0%A4%A/0-255.pbf",
    "/sprites/ofm_f384/ofm.js",
    "/sprites/ofm_f384/ofm@3x.png",
    `/sprites/ofm_f384/${"x".repeat(65)}.png`,
    `/sprites/${"x".repeat(65)}/ofm.png`,
    // Deeper than OpenFreeMap's tiles, or outside the world at that zoom.
    "/planet/20261115_080022_pt/15/0/0.pbf",
    "/planet/20261115_080022_pt/99/0/0.pbf",
    "/planet/20261115_080022_pt/0/1/0.pbf",
    "/planet/20261115_080022_pt/14/16384/0.pbf",
    "/planet/20261115_080022_pt/2/0/4.pbf",
    // A number written another way would be a second name for the same file.
    "/planet/20261115_080022_pt/03/4/5.pbf",
    "/planet/20261115_080022_pt/3/04/5.pbf",
    "/planet/20261115_080022_pt/3/4/00005.pbf",
    "/fonts/Noto%20Sans%20Regular/00000-00255.pbf",
    "/fonts/Noto%20Sans%20Regular/0-0255.pbf",
    // Not a build name.
    "/planet/latest/0/0/0.pbf",
    "/planet/20261115/0/0/0.pbf",
    "/planet/20261115_080022_pt_x/0/0/0.pbf",
    // A font the styles do not use, the same font twice, or a range that is not one glyph file.
    "/fonts/Comic%20Sans/0-255.pbf",
    "/fonts/Noto%20Sans%20Regular,Noto%20Sans%20Regular/0-255.pbf",
    "/fonts/Noto%20Sans%20Regular/1-256.pbf",
    "/fonts/Noto%20Sans%20Regular/0-511.pbf",
    "/fonts/Noto%20Sans%20Regular/65536-65791.pbf",
    "/https://example.com/styles/dark",
    "//example.com/styles/dark",
    "/%2F%2Fexample.com/styles/dark",
    "/styles/dark%00",
    "/b2/files",
  ];
  for (const path of refused) {
    const response = await map.get(path);
    assert.equal(response.status, 404, path);
    assert.deepEqual(ownHeaders(response), ["no-store", "text/plain; charset=utf-8", "nosniff", "sandbox; default-src 'none'"], path);
  }
  assert.deepEqual(map.upstreamRequests, []);
  assert.equal(map.cached.size, 0);
});

test("a caller over the rate limit gets 429, without asking OpenFreeMap", async () => {
  const map = setUp(() => json(style), false);
  const response = await map.get("/styles/dark");
  assert.equal(response.status, 429);
  assert.equal(response.headers.get("Retry-After"), "60");
  assert.deepEqual(ownHeaders(response), ["no-store", "text/plain; charset=utf-8", "nosniff", "sandbox; default-src 'none'"]);
  assert.deepEqual(map.upstreamRequests, []);
  assert.equal(map.cached.size, 0);
});

test("refuses every method but GET", async () => {
  const map = setUp(() => json(style));
  for (const method of ["POST", "PUT", "DELETE", "HEAD", "OPTIONS"]) {
    const response = await map.get("/styles/dark", { method });
    assert.equal(response.status, 405, method);
    assert.deepEqual(ownHeaders(response), ["no-store", "text/plain; charset=utf-8", "nosniff", "sandbox; default-src 'none'"], method);
  }
  assert.deepEqual(map.upstreamRequests, []);
});

test("a 404 from OpenFreeMap comes back in the proxy's own words and is kept for five minutes", async () => {
  const map = setUp(() => new Response("<html>not here</html>", { status: 404, headers: { "Content-Type": "text/html" } }));
  const response = await map.get("/planet/20261108_080022_pt/0/0/0.pbf");
  assert.equal(response.status, 404);
  assert.equal(await response.text(), "Not found");
  assert.equal(response.headers.get("Content-Type"), "text/plain; charset=utf-8");
  assert.equal(response.headers.get("Cache-Control"), "public, max-age=300");
  const asked = map.upstreamRequests.length;
  const again = await map.get("/planet/20261108_080022_pt/0/0/0.pbf");
  assert.equal(again.status, 404);
  assert.equal(map.upstreamRequests.length, asked);
});

test("the rate limit counts an IPv6 caller by its /64 network", () => {
  assert.equal(limiterKey("2001:db8:1:2:aaaa:bbbb:cccc:dddd"), "2001:db8:1:2::/64");
  assert.equal(limiterKey("2001:db8:1:2::1"), "2001:db8:1:2::/64");
  assert.equal(limiterKey("2001:0DB8:0001:0002:ffff::"), "2001:db8:1:2::/64");
  assert.equal(limiterKey("2001:db8::1"), "2001:db8:0:0::/64");
  assert.equal(limiterKey("::1"), "0:0:0:0::/64");
  assert.notEqual(limiterKey("2001:db8:1:2::1"), limiterKey("2001:db8:1:3::1"));
  assert.equal(limiterKey("203.0.113.7"), "203.0.113.7");
  assert.equal(limiterKey("::ffff:203.0.113.7"), "::ffff:203.0.113.7");
  assert.equal(limiterKey(null), "unknown");
});

test("any other OpenFreeMap error comes back with its status, in the proxy's own words, and is not cached", async () => {
  for (const status of [403, 429, 500, 503]) {
    // A tile under another build's name takes the other way through the proxy.
    for (const path of ["/fonts/Noto%20Sans%20Regular/0-255.pbf", "/planet/20261115_080022_pt/0/0/0.pbf", "/planet/20261108_080022_pt/0/0/0.pbf"]) {
      const failing = (url: string) => new Response(`<html>upstream said ${status}</html>`, { status, headers: { "Content-Type": "text/html" } });
      const map = setUp(openFreeMap(failing));
      const response = await map.get(path);
      assert.equal(response.status, status, path);
      assert.equal(await response.text(), "The map server answered with an error", path);
      assert.deepEqual(ownHeaders(response), ["no-store", "text/plain; charset=utf-8", "nosniff", "sandbox; default-src 'none'"], path);
      const asked = map.upstreamRequests.length;
      assert.equal((await map.get(path)).status, status, path);
      assert.equal(map.upstreamRequests.length, asked + 1, path);
      assert.deepEqual([...map.cached.keys()].filter((key) => key.endsWith(".pbf")), [], path);
    }
  }
});

test("answers 502, uncached, when OpenFreeMap can't be reached or redirects", async () => {
  const unreachable = setUp(() => {
    throw new TypeError("fetch failed");
  });
  assert.equal((await unreachable.get("/styles/dark")).status, 502);
  assert.equal(unreachable.cached.size, 0);

  const redirecting = setUp(() => new Response(null, { status: 302, headers: { Location: "https://example.com/styles/dark" } }));
  const response = await redirecting.get("/styles/dark");
  assert.equal(response.status, 502);
  assert.equal(response.headers.get("Location"), null);
  assert.equal(redirecting.cached.size, 0);
});

test("answers 502, uncached, for a style that would send the phone anywhere else", async () => {
  const elsewhere = [
    { ...style, glyphs: "https://fonts.example.com/{fontstack}/{range}.pbf" },
    { ...style, sprite: "https://tiles.openfreemap.org.example.com/sprites/ofm" },
    { ...style, sprite: [{ id: "default", url: `${upstream}/sprites/ofm_f384/ofm` }] },
    { ...style, sources: { ...style.sources, openmaptiles: { type: "vector", url: "https://example.com/planet" } } },
    { ...style, sources: { ...style.sources, places: { type: "geojson", data: "https://example.com/places.json" } } },
    { ...style, sources: undefined },
    "not a style",
  ];
  for (const answer of elsewhere) {
    const map = setUp(() => json(answer));
    assert.equal((await map.get("/styles/dark")).status, 502, JSON.stringify(answer));
    assert.equal(map.cached.size, 0);
  }
  const notJSON = setUp(() => new Response("<html>", { headers: { "Content-Type": "text/html" } }));
  assert.equal((await notJSON.get("/styles/dark")).status, 502);
});
