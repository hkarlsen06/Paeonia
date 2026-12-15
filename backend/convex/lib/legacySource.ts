import { listActiveMembers } from "./access";
import type { ReaderCtx, WriterCtx } from "./db";
import { refuseEncryption } from "./encryption";

/** Import is a separate owner-authorized path. Ordinary decoders never accept legacy plaintext. */
export type ImportScope = {
  userId: string;
  coupleId: string | null;
  partnerId: string | null;
};

/** Also run on a direct read by id. A previously scanned id cannot authorize an import after separation. */
export async function activeImportCouple(ctx: ReaderCtx, scope: ImportScope, coupleId: string): Promise<boolean> {
  if (!scope.partnerId || scope.partnerId === scope.userId || scope.coupleId !== coupleId) return false;
  const members = await listActiveMembers(ctx, coupleId);
  return members.length === 2 && members.every((m) => m.left_at === undefined) && members.some((m) => m.user_id === scope.userId) &&
    members.some((m) => m.user_id === scope.partnerId);
}

export type ImportField = {
  kind: string;
  object: string;
  revision: string;
  audience: "s" | "g" | "p";
  value: string;
  /** Only when the destination expects raw bytes instead of UTF-8. */
  encoding?: "base64";
  maxBytes: number;
};

export type ImportEdit = {
  fields: ImportField[];
  /** Called only after re-reading the source and authenticating all replacement fields in order. */
  apply: (ctx: WriterCtx, sealed: string[]) => Promise<void>;
};

/** Non-sensitive marker for an eligible row whose old representation cannot be upgraded. */
export const unsupportedImport = { unsupported: true } as const;

export type LegacySource = {
  /** Page by owner or current couple with one indexed paginate call. */
  scan: (ctx: ReaderCtx, scope: ImportScope, cursor: string | null) => Promise<{ ids: string[]; cursor: string | null }>;
  /** Repeat ownership and eligibility checks here. A caller can choose arbitrary ids. */
  read: (ctx: ReaderCtx, scope: ImportScope, id: string, revision: string, entropy?: string) =>
    Promise<ImportEdit | typeof unsupportedImport | null>;
};

export const noImports = { ids: [] as string[], cursor: null };

export function field(
  kind: string, object: string, revision: string, value: string, maxBytes: number, audience: ImportField["audience"] = "s",
): ImportField {
  if (!value || value.startsWith("p1.")) return refuseEncryption();
  return { kind, object: object.toLowerCase(), revision: revision.toLowerCase(), value, maxBytes, audience };
}

export function importPage(page: { page: Array<{ _id: string }>; isDone: boolean; continueCursor: string }) {
  return { ids: page.page.map((row) => row._id), cursor: page.isDone ? null : page.continueCursor };
}
