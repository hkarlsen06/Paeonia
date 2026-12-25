import { describe, expect, test } from "vitest";
import { applyPiccanteAction, newPiccanteState, piccanteView, type PiccanteSealedHide, type PiccanteState } from "./piccante";
const now = "2026-11-03T12:00:00.000Z";
const apply = (s: PiccanteState, user: string, action: Parameters<typeof applyPiccanteAction>[2]) => applyPiccanteAction(s, user, action, now);
/** What the phone sends: one commitment and one gated opening per tile. The server only checks the shape here. */
const sealedHide = (cells: number, revision = "rev"): PiccanteSealedHide => ({
  revision,
  commitments: Array.from({ length: cells }, (_, i) => `c${i}`),
  openings: Array.from({ length: cells }, (_, i) => `o${i}`),
  chili: "sealed-chili",
  note: "sealed-note",
});
function hidden() {
  let s = newPiccanteState("a", "b", 1, now);
  s = apply(s, "a", { kind: "size", size: 3 });
  s = apply(s, "a", { kind: "hide_sealed", sealed: sealedHide(9, "a-rev") });
  return apply(s, "b", { kind: "hide_sealed", sealed: sealedHide(9, "b-rev") });
}
describe("Piccante rules", () => {
  test("every round starts sealed, and an unsealed state is refused", () => {
    const initial = newPiccanteState("a", "b", 1, now);
    expect(initial.sealed).toBe(true);
    expect(() => apply({ ...initial, sealed: undefined }, "a", { kind: "size", size: 3 })).toThrow(/encryption/);
  });
  test("either member can choose and becomes the first hider", () => {
    const initial = newPiccanteState("a", "b", 1, now);
    expect(initial.turn_user_id).toBeUndefined();
    expect(() => apply(initial, "outsider", { kind: "size", size: 3 })).toThrow();
    for (const chooser of ["a", "b"]) {
      const sized = apply(initial, chooser, { kind: "size", size: 5 });
      expect(sized).toMatchObject({ starter_user_id: chooser, turn_user_id: chooser, phase: "hiding", size: 5 });
      expect(sized.partner_user_id).toBe(chooser === "a" ? "b" : "a");
      expect(() => apply(sized, sized.partner_user_id, { kind: "hide_sealed", sealed: sealedHide(25) })).toThrow();
    }
  });
  test("starter hides first, second hider bites first", () => {
    const s = hidden();
    expect(s).toMatchObject({ phase: "biting", turn_user_id: "b" });
    expect(s.chilis.map(c => c.user_id)).toEqual(["a", "b"]);
    expect(() => apply(s, "a", { kind: "bite", tile: 2 })).toThrow();
  });
  test("a bite waits for a phone to open the tile, then the turn passes", () => {
    const s = hidden();
    const bitten = apply(s, "b", { kind: "bite", tile: 1 });
    expect(bitten.pending_bite).toMatchObject({ tile: 1, user_id: "b" });
    expect(bitten.bites).toEqual([]);
    expect(() => apply(bitten, "a", { kind: "bite", tile: 2 })).toThrow();
    const safe = apply(bitten, "a", { kind: "resolve", tile: 1, chili: false });
    expect(safe.turn_user_id).toBe("a");
    expect(safe.pending_bite).toBeUndefined();
    expect(safe.bites).toMatchObject([{ tile: 1, user_id: "b" }]);
    expect(() => apply(safe, "a", { kind: "bite", tile: 1 })).toThrow();
    expect(() => apply(s, "a", { kind: "resolve", tile: 1, chili: false })).toThrow();
    expect(() => apply(bitten, "a", { kind: "resolve", tile: 2, chili: false })).toThrow();
  });
  test("a chili burns the biter", () => {
    const bitten = apply(hidden(), "b", { kind: "bite", tile: 0 });
    const s = apply(bitten, "a", { kind: "resolve", tile: 0, chili: true });
    expect(s).toMatchObject({ phase: "finished", loser_user_id: "b", winner_user_id: "a" });
    expect(s.turn_user_id).toBeUndefined();
    expect(() => apply(s, "a", { kind: "bite", tile: 2 })).toThrow();
  });
  test("a sniff is limited to once, keeps the turn and records no verdict", () => {
    const s = hidden();
    const sniffed = apply(s, "b", { kind: "sniff", tile: 0 });
    expect(sniffed.sniffs).toEqual([{ user_id: "b", tile: 0 }]);
    expect(sniffed.turn_user_id).toBe("b");
    expect(() => apply(sniffed, "b", { kind: "sniff", tile: 1 })).toThrow();
  });
  test("validates dimensions, tile bounds, hide order and the hide's shape", () => {
    const s = newPiccanteState("a", "b", 1, now);
    expect(() => apply(s, "b", { kind: "hide_sealed", sealed: sealedHide(9) })).toThrow();
    for (const size of [0, 2, 6, 3.5, Number.NaN]) expect(() => apply(s, "a", { kind: "size", size })).toThrow();
    const sized = apply(s, "a", { kind: "size", size: 3 });
    expect(() => apply(sized, "a", { kind: "hide_sealed", sealed: sealedHide(8) })).toThrow();
    expect(() => apply(sized, "a", { kind: "hide_sealed", sealed: { ...sealedHide(9), openings: [] } })).toThrow();
    expect(() => apply(sized, "outsider", { kind: "hide_sealed", sealed: sealedHide(9) })).toThrow();
    const hid = apply(sized, "a", { kind: "hide_sealed", sealed: sealedHide(9) });
    expect(() => apply(hid, "a", { kind: "hide_sealed", sealed: sealedHide(9) })).toThrow();
    const both = hidden();
    for (const tile of [-1, 9, 1.5, Number.NaN]) expect(() => apply(both, "b", { kind: "bite", tile })).toThrow();
  });
  test("rematch swaps starter and resets secrets", () => {
    expect(() => apply(hidden(), "a", { kind: "rematch" })).toThrow();
    const bitten = apply(hidden(), "b", { kind: "bite", tile: 0 });
    const finished = apply(bitten, "a", { kind: "resolve", tile: 0, chili: true });
    expect(apply(finished, "a", { kind: "rematch" })).toMatchObject({
      game_number: 2, starter_user_id: "b", phase: "choosing", chilis: [], bites: [], sniffs: [], sealed: true,
    });
  });
  test("projection never contains the partner's chili, note or openings before a tile is opened", () => {
    const before = hidden();
    const state = apply(before, "b", { kind: "sniff", tile: 0 });
    const game = { id: "game", version: 1, wins_by_user: {}, games_finished: 0 };
    const a = piccanteView(state, game, "a");
    expect(a).toMatchObject({ my_chili: null, my_note: null, my_sniff: null, chilis: [] });
    expect(a.sealed.mine).toEqual({ chili: "sealed-chili", note: "sealed-note" });
    expect(a.sealed.results).toEqual([]);
    expect(a.sealed.openings).toEqual([]);
    const b = piccanteView(state, game, "b");
    expect(b.sealed.sniff).toMatchObject({ tile: 0, user_id: "a", value: "o0" });
    expect(a.sealed.hiders).toHaveLength(2);
    for (const hider of a.sealed.hiders) {
      for (const key of ["chili", "note", "openings"]) expect(hider).not.toHaveProperty(key);
    }
    expect(JSON.stringify(a.sealed)).not.toContain("o5");
    const bitten = apply(state, "b", { kind: "bite", tile: 0 });
    expect(piccanteView(bitten, game, "a").sealed.pending_bite).toEqual({ tile: 0, user_id: "b" });
    const end = piccanteView(apply(bitten, "a", { kind: "resolve", tile: 0, chili: true }), game, "a");
    expect(end.sealed.results).toHaveLength(2);
  });
});
