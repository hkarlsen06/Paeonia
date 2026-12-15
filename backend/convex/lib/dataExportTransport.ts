import { PART_MAX_FILES } from "./dataExportPlan";

/**
 * The phone gets compressed JSON containing the original signed fields, and each encrypted file
 * unchanged. It checks the whole part against the authenticated response before reading this index.
 * Lengths are byte counts. A four-byte big-endian count precedes the UTF-8 index, then the entries
 * follow in order with no padding. Only the phone creates a readable ZIP.
 */
export type PartIdentity = {
  export_id: string;
  user_id: string;
  scope_hash: string;
  part_number: number;
  part_count: number;
};

type Entry = {
  path: string;
  bytes: number;
  size: number;
  kind: "rows" | "index" | "media";
};

const encoder = new TextEncoder();

export class DataExportTransport {
  private readonly entries: Entry[] = [];
  private readonly payloads: BlobPart[] = [];

  constructor(private readonly identity: PartIdentity) {}

  private add(path: string, kind: Entry["kind"], content: Blob, size: number) {
    this.entries.push({ path, kind, bytes: content.size, size });
    this.payloads.push(content);
  }

  addFile(name: string, data: Uint8Array) {
    this.add(name, "index", new Blob([data as BlobPart]), data.length);
  }

  addDeflatedBlob(name: string, blob: Blob, _crc: number, size: number) {
    this.add(name, "rows", blob, size);
  }

  addStoredBlob(name: string, blob: Blob) {
    this.add(name, "media", blob, blob.size);
  }

  toBlob(): Blob {
    const header = encoder.encode(JSON.stringify({ version: 3, ...this.identity, entries: this.entries }));
    if (header.length > 1024 * 1024 || this.entries.length > PART_MAX_FILES + 2) throw new Error("export index too large");
    const size = new ArrayBuffer(4);
    new DataView(size).setUint32(0, header.length);
    return new Blob([size, header as BlobPart, ...this.payloads], { type: "application/octet-stream" });
  }
}
