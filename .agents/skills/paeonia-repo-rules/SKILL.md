---
name: paeonia-repo-rules
description: Encode a repeated mistake as a structure, type, or check in `scripts/check-repo-rules.mjs` and prove it fails on the past bug. Use when the developer repeats a correction or asks for a repo check.
---

# Paeonia repo rules

When the developer corrects the same mistake twice, make the mistake impossible. Pick the first option that works:

1. A structure that cannot express the mistake.
2. A type that rejects it.
3. A rule in `scripts/check-repo-rules.mjs` whose error message names the fix.

Prove the check fails on the past mistake, then passes on the current tree with `node scripts/check-repo-rules.mjs`.
