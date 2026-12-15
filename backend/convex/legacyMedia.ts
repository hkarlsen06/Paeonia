import { v } from "convex/values";
import { internal } from "./_generated/api";
import { httpAction, internalMutation, query } from "./_generated/server";
import { mutation } from "./lib/functions";
import { sha256Hex } from "./lib/crypto";
import { refuseEncryption } from "./lib/encryption";
import { requireImportScope } from "./lib/legacyAuthorization";
import { discoverMedia } from "./lib/legacyMediaSource";
import {
  beginMediaImport, checkMediaImport, commitMediaImport, expireMediaImport, stageMediaImport,
  type LegacyDownload,
} from "./lib/legacyMediaTickets";

export const discover = query({
  args: { proof: v.string(), cursor: v.optional(v.string()) },
  handler: async (ctx, args) => {
    const cursor = args.cursor ?? "";
    if (cursor.length > 8192) return refuseEncryption();
    const scope = await requireImportScope(ctx, args.proof, `media-list:${await sha256Hex(cursor)}`);
    return discoverMedia(ctx, scope, cursor || null);
  },
});

export const reserve = mutation({
  args: { proof: v.string(), asset_id: v.string(), version: v.string() },
  handler: beginMediaImport,
});

export const stage = mutation({
  args: {
    proof: v.string(), ticket: v.string(), storage_id: v.id("_storage"),
    byte_size: v.number(), sha256: v.string(), encrypted_descriptor: v.string(),
    shared_encrypted_descriptor: v.optional(v.string()), accessibility_text: v.optional(v.string()),
    sealed_bounds: v.optional(v.string()),
  },
  handler: stageMediaImport,
});

export const commit = mutation({
  args: {
    proof: v.string(), ticket: v.string(), asset_id: v.string(), challenge: v.string(), sha256: v.string(),
  },
  handler: commitMediaImport,
});

export const expire = internalMutation({
  args: { ticket: v.string() },
  handler: expireMediaImport,
});

export const download = internalMutation({
  args: { proof: v.string(), ticket: v.string(), phase: v.string() },
  handler: checkMediaImport,
});

// No bearer links are minted for old plaintext. The bearer and fresh action proof
// are both required on this GET and the link cannot outlive membership or consent.
export const serve_legacy_media = httpAction(async (ctx, request): Promise<Response> => {
  const proof = request.headers.get("X-Paeonia-Proof");
  const ticket = request.headers.get("X-Paeonia-Ticket");
  const phase = request.headers.get("X-Paeonia-Phase");
  const denied = () => new Response(null, { status: 403, headers: { "Cache-Control": "no-store" } });
  if (!proof || !ticket || (phase !== "source" && phase !== "check")) return denied();
  try {
    const target: LegacyDownload = await ctx.runMutation(internal.legacyMedia.download, { proof, ticket, phase });
    const blob = await ctx.storage.get(target.storage_id);
    if (!blob || blob.size !== target.size) return denied();
    return new Response(blob.stream(), {
      status: 200,
      headers: {
        "Content-Type": "application/octet-stream",
        "Content-Length": String(blob.size),
        "Cache-Control": "private, no-store",
        "X-Content-Type-Options": "nosniff",
        "X-Paeonia-Challenge": target.challenge,
      },
    });
  } catch {
    return denied();
  }
});
