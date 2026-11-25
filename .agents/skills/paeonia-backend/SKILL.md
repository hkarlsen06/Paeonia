---
name: paeonia-backend
description: Paeonia's Convex backend. Use before changing backend/convex code, function contracts, tables, auth or deploys.
---

# Paeonia backend

Paths are relative to `backend/`. Run `npm run typecheck` and `npm test` there. To try a branch on a simulator, use `scripts/local-backend`. Commands against `api.paeonia.no` need `CONVEX_SELF_HOSTED_URL` and `CONVEX_SELF_HOSTED_ADMIN_KEY` in the shell environment, never in a committed file.

When a change needs outside setup, make a script or `scripts/deploy-backend` do it idempotently, as `scripts/ensure-clerk-jwt-template` does for the Clerk JWT template. Leave a manual step only when it needs me (DNS, credentials, a purchase), and say why.

Read the reference for the part you change:

| Change | Read |
|---|---|
| A function's arguments, results, errors, or a table's fields | [contract.md](contract.md) |
| Sign-in, Clerk, bans, admins, account deletion | [auth.md](auth.md) |
| Any insert, patch or delete | [write-helpers.md](write-helpers.md) |
| Tests that use time, pushes, workpools or presence | [tests.md](tests.md) |
| Local backend, deploys, `one-s`, backups, env vars, PostHog CLI, breach notice | `backend/docs/hosted-deployment.md` |
| RPC contracts, offline `runClientOperation` replay, "Download my data" registry | `backend/docs/function-contracts.md` |
| APNs, workpools, paginated crons, relationship cleanup, retention | `backend/docs/scheduling-and-push.md` |
| Games registry, presence rooms, the drawing relay, the map proxy | `backend/docs/games-and-relay.md` |
| File uploads, quotas, signed `GET /media` URLs, partner nicknames | `backend/docs/media-storage.md` |

## Module layout
- Keep the import graph of a query module small. Convex loads and evaluates every module a function imports on every call, and `import()` is not allowed in queries and mutations. On a local backend a function that imports about 400 KB of bundled code costs about 1 ms more per call than one that imports 100 KB, and the hosted server is about four times slower. A module with queries must not import `lib/gameRegistry.ts`, which pulls in every game. Put the code that needs it in its own module and call it with `ctx.runMutation`, as `games.ts` does with `gameHooks.ts` and `relationship.ts` does with `relationshipJobs.ts` (`lib/relationshipEnd.ts` reaches every game through `lib/badges.ts`). `lib/mediaOrphans.ts` also stays free of the game libraries and asks `lib/gameMediaReferences.ts` whether a game still shows a file.
- `convex/lib/gameWords.ts` imports `games/words/en.json` and `nb.json` into the bundle, so a word list change needs a deploy.
