import { describe, expect, test } from "vitest";
import { crc32, deflateRaw } from "./zip";

describe("zip helpers", () => {
  test("crc32 matches the standard check value", () => {
    expect(crc32(new TextEncoder().encode("123456789"))).toBe(0xcbf43926);
  });

  test("deflateRaw output inflates back to the input and is smaller for repetitive text", async () => {
    const text = new TextEncoder().encode("Paeonia ".repeat(500));
    const deflated = await deflateRaw(text);
    expect(deflated.length).toBeLessThan(text.length);
    const stream = new Blob([deflated as BlobPart]).stream().pipeThrough(new DecompressionStream("deflate-raw"));
    expect(new Uint8Array(await new Response(stream).arrayBuffer())).toEqual(text);
  });
});
