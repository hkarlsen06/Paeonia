// Readers for the data export tests: the transport a part is served as, and a ZIP file. The two dots in the file name keep Convex from bundling it.
import { crc32 } from "./lib/zip";

async function inflateRaw(bytes: Uint8Array): Promise<Uint8Array> {
  const stream = new Blob([bytes as BlobPart]).stream().pipeThrough(new DecompressionStream("deflate-raw"));
  return new Uint8Array(await new Response(stream).arrayBuffer());
}

/** Reads every file of a zip through its central directory, and checks each CRC-32. */
export async function readZip(bytes: Uint8Array): Promise<Map<string, Uint8Array>> {
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  let end = bytes.length - 22;
  while (end >= 0 && view.getUint32(end, true) !== 0x06054b50) end -= 1;
  if (end < 0) throw new Error("not a zip file");
  const count = view.getUint16(end + 10, true);
  let offset = view.getUint32(end + 16, true);
  const files = new Map<string, Uint8Array>();
  for (let index = 0; index < count; index += 1) {
    if (view.getUint32(offset, true) !== 0x02014b50) throw new Error("bad central directory");
    const method = view.getUint16(offset + 10, true);
    const crc = view.getUint32(offset + 16, true);
    const compressedSize = view.getUint32(offset + 20, true);
    const size = view.getUint32(offset + 24, true);
    const nameLength = view.getUint16(offset + 28, true);
    const extraLength = view.getUint16(offset + 30, true);
    const commentLength = view.getUint16(offset + 32, true);
    const localOffset = view.getUint32(offset + 42, true);
    const name = new TextDecoder().decode(bytes.subarray(offset + 46, offset + 46 + nameLength));
    const dataStart = localOffset + 30 + view.getUint16(localOffset + 26, true) + view.getUint16(localOffset + 28, true);
    const raw = bytes.subarray(dataStart, dataStart + compressedSize);
    const data = method === 8 ? await inflateRaw(raw) : raw;
    if (data.length !== size || crc32(data) !== crc) throw new Error(`${name} is damaged`);
    files.set(name, data);
    offset += 46 + nameLength + extraLength + commentLength;
  }
  return files;
}

export const textOf = (files: Map<string, Uint8Array>, name: string): string => {
  const data = files.get(name);
  if (!data) throw new Error(`${name} is not in the zip`);
  return new TextDecoder().decode(data);
};
export const jsonOf = <T = Record<string, unknown>[]>(files: Map<string, Uint8Array>, name: string): T =>
  JSON.parse(textOf(files, name)) as T;

/**
 * Reads one served part: a four-byte index length, the JSON index, then each entry's bytes in order.
 * Data files come back inflated, so the map is keyed and read like the files of the finished archive.
 */
export async function readTransport(bytes: Uint8Array): Promise<Map<string, Uint8Array>> {
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const headerLength = view.getUint32(0);
  const index = JSON.parse(new TextDecoder().decode(bytes.subarray(4, 4 + headerLength))) as {
    entries: { path: string; bytes: number; size: number; kind: "rows" | "index" | "media" }[];
  };
  const files = new Map<string, Uint8Array>();
  let offset = 4 + headerLength;
  for (const entry of index.entries) {
    const raw = bytes.subarray(offset, offset + entry.bytes);
    offset += entry.bytes;
    const data = entry.kind === "rows" ? await inflateRaw(raw) : new Uint8Array(raw);
    if (data.length !== entry.size) throw new Error(`${entry.path} is damaged`);
    files.set(entry.path, data);
  }
  if (offset !== bytes.length) throw new Error("part has trailing bytes");
  return files;
}
