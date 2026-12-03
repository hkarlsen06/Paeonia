---
name: paeonia-backend
description: Paeonia's Convex backend. Use before changing backend/convex code, function contracts, tables, auth or deploys.
---

# Paeonia backend

Paths are relative to `backend/`. Commands against `api.paeonia.no` need `CONVEX_SELF_HOSTED_URL` and `CONVEX_SELF_HOSTED_ADMIN_KEY` in the shell environment, never in a committed file.

Most functions and `lib/` helpers carry a comment that states their rules. Read it before you change one.

When a change needs outside setup, make a script or `scripts/deploy-backend` do it idempotently, as `scripts/ensure-clerk-jwt-template` does for the Clerk JWT template. Leave a manual step only when it needs me (DNS, credentials, a purchase), and say why.

Read the reference for the part you change:

| Change | Read |
|---|---|
| A function's arguments, results, errors, or a table's fields | [contract.md](contract.md) |
| Sign-in, Clerk, bans, admins, account deletion | [auth.md](auth.md) |
| Any insert, patch or delete, crons, pushes, media, retention | [write-helpers.md](write-helpers.md) |
| Tests that drive workpools or presence timeouts | [tests.md](tests.md) |
| Local backend, deploys, `one-s`, backups, env vars, PostHog CLI, breach notice | `backend/docs/hosted-deployment.md` |
| Games, the live relay, the map proxy | `backend/docs/games-and-relay.md` |
| "Download my data" | `docs/privacy-and-data-export.md` |

## Module layout

- Keep the import graph of a query module small. Convex evaluates every imported module on every call and allows no `import()` in queries and mutations. Each extra 300 KB of bundled code costs about 1 ms per call locally and four times that hosted. A module with queries must not import `lib/gameRegistry.ts`, which pulls in every game. Put that code in its own module and call it with `ctx.runMutation`, as `games.ts` does with `gameHooks.ts` and `relationship.ts` does with `relationshipJobs.ts` (`lib/relationshipEnd.ts` reaches every game through `lib/badges.ts`). `lib/mediaOrphans.ts` also stays free of the game libraries and asks `lib/gameMediaReferences.ts` whether a game still shows a file.
