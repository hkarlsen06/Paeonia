// The files the App Review demo couple shows: the partner's widget drawing, their Draw & Guess
// drawing and the memory photos. A mutation cannot create a stored file, so
// `ios/Scripts/mint-review-codes.mjs` uploads these for each demo partner and `review:stage_review_demo_media`
// checks them against this list. The mint script imports this file with bun, so it imports nothing.

type DemoPhoto = {
  /** From the repository root. */
  path: string;
  sha256: string;
  bytes: number;
  contentType: "image/jpeg";
  width: number;
  height: number;
};

type DemoDrawing = {
  /** From the repository root. */
  path: string;
  sha256: string;
  bytes: number;
  contentType: "application/octet-stream";
  /** What PencilKit reports for the drawing, which the widget payload carries. */
  strokes: number;
  points: number;
  bounds: { x: number; y: number; width: number; height: number; canvasSide: number };
};

const PHOTOS = "scripts/assets/app-store/photos";

export const REVIEW_DEMO_MEDIA = {
  widget_drawing: {
    path: "scripts/assets/app-store/widget-drawing-plane-en.pkdrawing",
    sha256: "d7a71bb5ededfc77bc2abac2827388f8a8e4b44d817708cbc97ae14ad26714dc",
    bytes: 22340,
    contentType: "application/octet-stream",
    strokes: 44,
    points: 765,
    bounds: { x: 26, y: 36, width: 277, height: 241, canvasSide: 320 },
  },
  guess_drawing: {
    path: "scripts/assets/app-store/game-drawing-snail.pkdrawing",
    sha256: "09ac76dcc76635c1bb05d2cf000a92e8725a7801362eecb9c04aa37c48420015",
    bytes: 27943,
    contentType: "application/octet-stream",
    strokes: 14,
    points: 1059,
    bounds: { x: 33, y: 42, width: 274, height: 219, canvasSide: 320 },
  },
  beach_dunes: {
    path: `${PHOTOS}/beach-dunes.jpg`,
    sha256: "cd784e51b0ef927539de1ff98e9774dacdf40989855b1598837249534723c302",
    bytes: 401469,
    contentType: "image/jpeg",
    width: 1143,
    height: 1600,
  },
  beach_ice_cream: {
    path: `${PHOTOS}/beach-ice-cream.jpg`,
    sha256: "4961118d6fd8fe0e0d8b49e28cf83f7f5e7dbca4bf9dbcad8ace42e5b210739b",
    bytes: 161356,
    contentType: "image/jpeg",
    width: 1600,
    height: 1247,
  },
  copenhagen_nyhavn: {
    path: `${PHOTOS}/copenhagen-nyhavn.jpg`,
    sha256: "95c6e9825fbd2a89a1b379b9cd7682398bab1fc884a6193f459ad5cee28cf234",
    bytes: 557389,
    contentType: "image/jpeg",
    width: 1600,
    height: 1067,
  },
  copenhagen_cafe: {
    path: `${PHOTOS}/copenhagen-cafe.jpg`,
    sha256: "7bca83d0461fba3699170b43552cdb6f1f74554ad9b386a940cfbf612a6bfcda",
    bytes: 186521,
    contentType: "image/jpeg",
    width: 1600,
    height: 1069,
  },
  cabin_lake: {
    path: `${PHOTOS}/cabin-lake.jpg`,
    sha256: "7bfe32a0a246c05ff907ba78aa2c77e50c69479a2b975912ca711323a3cae30c",
    bytes: 549426,
    contentType: "image/jpeg",
    width: 1067,
    height: 1600,
  },
  cabin_living_room: {
    path: `${PHOTOS}/cabin-living-room.jpg`,
    sha256: "91bccd66fc353ea83ab11796127fa2b927ce8d7d28b2a68500aa8eea95219021",
    bytes: 263883,
    contentType: "image/jpeg",
    width: 1068,
    height: 1600,
  },
  cabin_cocoa: {
    path: `${PHOTOS}/cabin-cocoa.jpg`,
    sha256: "0109bd21be95db1aa6d2144cb1e38ec6cdec5ade4494769c1ee848f12fad0527",
    bytes: 222824,
    contentType: "image/jpeg",
    width: 1600,
    height: 1068,
  },
} as const satisfies Record<string, DemoPhoto | DemoDrawing>;

export type ReviewDemoMediaKey = keyof typeof REVIEW_DEMO_MEDIA;
export type ReviewDemoPhotoKey = {
  [Key in ReviewDemoMediaKey]: (typeof REVIEW_DEMO_MEDIA)[Key]["contentType"] extends "image/jpeg" ? Key : never;
}[ReviewDemoMediaKey];

export const REVIEW_DEMO_MEDIA_KEYS = Object.keys(REVIEW_DEMO_MEDIA) as ReviewDemoMediaKey[];

/**
 * Each demo partner's profile photo and avatar decoration, by slot. The photos are generated and
 * show no real person. The mint script uploads them, and `review:set_review_demo_partner_portrait`
 * puts them on the partner's profile, which outlives every demo couple.
 */
export const REVIEW_DEMO_PORTRAITS = {
  1: {
    path: "scripts/assets/app-store/portraits/alex.jpg",
    sha256: "a13e4ee37282c7f776f110fa22b054c851fb856a5d413044cf146e73c6cffec9",
    bytes: 250550,
    contentType: "image/jpeg",
    width: 1024,
    height: 1024,
    decoration: "woodland",
  },
  2: {
    path: "scripts/assets/app-store/portraits/sam.jpg",
    sha256: "e401378d215ea0028c2f59d20ab2c0950c17ee795a957aa7d52dfb6915e7969c",
    bytes: 204552,
    contentType: "image/jpeg",
    width: 1024,
    height: 1024,
    decoration: "peony",
  },
  3: {
    path: "scripts/assets/app-store/portraits/nora.jpg",
    sha256: "ec541d460e0fecc971c9cf5307fa50cca8605bb0a7c6904f2efcbee7f1b16734",
    bytes: 190856,
    contentType: "image/jpeg",
    width: 1024,
    height: 1024,
    decoration: "winter",
  },
} as const satisfies Record<number, DemoPhoto & { decoration: string }>;
