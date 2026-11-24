# Backend agent guidance

Paeonia's backend is a self-hosted Convex deployment.

## Topic guides

Read the relevant guide before changing code in these areas:

| Area | Guide |
|---|---|
| Local worktree backend (`scripts/local-backend`), deploying `main` (`scripts/deploy-backend`), `one-s` Docker/R2/backups/restore, env vars, PostHog CLI, breach notice | [docs/hosted-deployment.md](docs/hosted-deployment.md) |
| Non-obvious RPC contracts, offline `runClientOperation` replay rules, "Download my data" export registry | [docs/function-contracts.md](docs/function-contracts.md) |
| APNs delivery, workpools, paginated crons, relationship cleanup, record retention cutoffs | [docs/scheduling-and-push.md](docs/scheduling-and-push.md) |
| Games backend registry, presence rooms, Cloudflare live drawing relay, OpenFreeMap map proxy | [docs/games-and-relay.md](docs/games-and-relay.md) |
| Convex file uploads, quotas, signed `GET /media` URLs, private partner nicknames (`nameForViewer`) | [docs/media-storage.md](docs/media-storage.md) |

## Layout

Paths below are relative to `backend/`. Everything that more than one feature module needs lives in `convex/lib/` (plain helpers, no registered functions). `convex/*.test.ts` hold the `convex-test` tests next to their module.

- Keep the import graph of a query module small. Convex loads and evaluates every module a function imports on every call, and `import()` is not allowed in queries and mutations. On a local backend a function that imports about 400 KB of bundled code costs about 1 ms more per call than one that imports 100 KB, and the hosted server is about four times slower. A module with queries must not import `lib/gameRegistry.ts`, which pulls in every game. Put the code that needs it in its own module and call it with `ctx.runMutation`, as `games.ts` does with `gameHooks.ts` and `relationship.ts` does with `relationshipJobs.ts` (`lib/relationshipEnd.ts` reaches every game through `lib/badges.ts`). `lib/mediaOrphans.ts` also stays free of the game libraries and asks `lib/gameMediaReferences.ts` whether a game still shows a file.
- `convex/lib/gameWords.ts` imports `games/words/en.json` and `nb.json` into the bundle, so a word list change needs a deploy.

## iOS contract

The iOS app subscribes to reads over the ConvexMobile WebSocket client and writes the results into its local store, so partner changes show up live. Writes and one-shot reads go over the HTTP API (`POST /api/mutation`, `/api/query`, `/api/action` with `{"path","args","format":"json"}`) through the app's offline outbox, and the widget extension uses HTTP only. Both the HTTP calls and the socket use a token from the Clerk JWT template `convex` (claims `{"aud": "convex"}`, lifetime 15 minutes). The socket needs the long lifetime because every new token on a socket makes Convex re-run all of that phone's subscribed queries. With the 60-second session token, that happened about every 50 seconds per open app. `PaeoniaConvexAuthProvider` fetches the template token a minute before the old one expires. The HTTP client asks for the same token (`PaeoniaClerk.convexToken`), so the two share one fetch. Clerk keeps template tokens in memory only, so `ConvexTokenStore` (`ios/PaeoniaShared/`) saves the last one in the keychain with its Clerk session id, and a launch within its 15 minutes sends it without asking Clerk. Signing out clears it. `scripts/deploy-backend` runs `scripts/ensure-clerk-jwt-template` with the deployment's `CLERK_SECRET_KEY` on every deploy, which creates the template or corrects its claims and lifetime, so a new Clerk instance needs no dashboard setup.

The conventions below come from the functions ported from Supabase. Follow them for new functions so the code stays consistent. They are not a compatibility promise: rename a function, change its arguments, or reshape its result when that helps, and update the iOS caller in the same change.

- The export name is the Supabase function name, unchanged (`create_memory`). The path is `<module>:<name>`, for example `memories:create_memory`.
- Argument names are the SQL parameter names, unchanged, including the `p_` prefix. Optional SQL parameters with defaults become `v.optional(...)`; `null` must also be accepted where SQL accepted NULL (`v.optional(v.union(v.null(), ...))`).
- The return value is the JSON PostgREST returned: `jsonb` results keep their keys; `returns table`/`setof` become an array of row objects with the SQL column names; a scalar becomes the bare value; `void` becomes `null`.
- Reads are public `query` functions so the app can subscribe to them. A query must not depend on the clock for which rows it picks, because Convex re-runs it only when the data it read changes. Pass the day or cursor as an argument instead, and let a cron write time-based state changes (expired entitlements, broken streaks, expired invites) so subscribers update. Reads that must write (get-or-create, rate-limit bookkeeping) or that sign time-limited URLs (`get_media_signed_url`) stay mutations. The app calls an `ensure` mutation such as `get_or_create_widget_canvas` or `start_daily_challenge_snapshot` once, then subscribes to the matching query.
- Writes are public `mutation`s or `action`s. Service-role or operator-only SQL functions become `internalMutation`/`internalQuery`/`internalAction` and are run with `npx convex run`.
- Errors use `fail(code, message)` from `lib/errors.ts`, which throws `ConvexError({ code, message })`. Keep the exact SQL `raise exception` message and SQLSTATE code. The app matches substrings such as `stale location update`, `revision conflict`, `40001`, and `pairing_invite_secrets_code_hash_unique`.

## Data conventions

- Field names stay snake_case, matching the SQL columns.
- Tables with a uuid primary key keep it as a string field `id` (client-supplied where the RPC accepted one, otherwise `crypto.randomUUID()`), with an index `by_uuid` on `["id"]`. `by_id` is a reserved Convex index name. Look rows up through `lib/db.ts` helpers, never by scanning.
- Tables with composite or natural primary keys keep those columns and get a unique-by-convention index on them.
- Foreign keys are uuid strings. Convex does not enforce them: check existence where the SQL foreign key mattered, and perform `on delete cascade` and `set null` behavior explicitly in the deletion code.
- Unique constraints become an index lookup before the insert in the same mutation. Mutations are serializable, so this is race-free.
- Timestamps are ISO-8601 UTC strings from `nowIso()` (`Date.prototype.toISOString`, millisecond precision). Compare them as strings only when both came from `toISOString`. Dates are `YYYY-MM-DD` strings.
- `bytea` columns become lowercase hex strings (`sha256Hex` in `lib/crypto.ts`).
- `jsonb` columns use specific object validators when the shape is fixed, otherwise `v.any()`.
- Check constraints with a fixed value list become `v.union(v.literal(...))`. Length, range, and cross-column checks are enforced in write helpers with `fail("23514", ...)`.
- Do not store derived data that SQL computed in views. Compute it in the reading function.
- Nullable SQL columns are `v.optional(...)` and are omitted when the value is null. Nothing stores `null`. To clear a column, patch it to `undefined`. Reading code converts a missing field to `null` in API output (`orNull` in `lib/db.ts`). Argument validators still accept `null` where SQL did (see the iOS contract). Seed JSON files contain explicit `null`s, so loaders must drop them (`omitNulls` in `lib/db.ts`).
- Every uuid argument passes through `uuidArg` (or `optionalUuidArg`) from `lib/ids.ts` before use. iOS sends uppercase uuids, Postgres accepted any case, and Convex compares strings exactly. The helper lowercases and fails with `22P02 invalid input syntax for type uuid: "<value>"`. Stored uuids are always lowercase.
- Every timestamp argument passes through `timestampArg` (or `optionalTimestampArg`), which normalizes to `toISOString()` form and fails with `22007`. iOS sends ISO-8601 with fractional seconds, sometimes with a `+00:00` offset. Date arguments (`YYYY-MM-DD`) use `dateArg`.
- API output uses snake_case keys and `toISOString()` timestamps. iOS decodes them without key conversion.
- Index names are `by_<col>_<col>` and Convex limits them to 64 characters. Partial SQL indexes became full indexes: filter the rest in code. To match a missing optional field in an index, use `.eq("field", undefined)`.
- `app_runtime_secrets` has no table. Its values are environment variables. The `users` table also has `claim_display_name`, the last Clerk display name seen, used to detect provider name changes.
- `schema.ts` comments list the SQL foreign key delete behavior per table. Convex enforces none of it.

## Auth and authorization

- Clerk issues the JWT. `convex/auth.config.ts` trusts the Clerk issuer with `applicationID: "convex"`. Both the session token (Convex integration) and the `convex` JWT template carry `aud: convex`. A ban or deleted account takes effect on the next call whatever the token's lifetime, because every call looks the user up.
- `users` maps the Clerk `subject` to the Paeonia uuid that every other table references. `lib/auth.ts` exports `getCurrentUserId(ctx)` (returns null when signed out or not yet provisioned), `requireUserId(ctx)` (fails with `42501 authenticated user required`), and `ensureCurrentUser(ctx)` (mutations only). `ensureCurrentUser` replaces the `auth.users` triggers: it creates the `users` row and the profile from the Clerk identity claims on the first authenticated call.
- Convex has no row level security, so every public function performs the membership, entitlement, block, and ownership checks explicitly, using the helpers in `lib/access.ts`.
- Never trust a user id, couple id, or role from arguments for authorization. Derive them from the session.
- Access helpers take the user id explicitly, for example `canAccessCoupleContent(ctx, userId, coupleId)`. Get `userId` from `requireUserId` once per function and pass it down.
- `is_admin` was always false, so `isAdmin()` in `lib/access.ts` returns false. It is about content access, and no app user gets more of that. The admin area is separate: `admin.ts` checks the caller's Clerk user id against `PAEONIA_ADMIN_CLERK_USER_IDS` on every call (`lib/admins.ts`), and only lets admins search users, ban, unban, read the audit log (`admin_audit_log`), list the open reports and correction requests, and mark one as handled. `close_report` applies the `dismiss` moderation action, and `close_correction_request` completes the request with the code behind `operator_resolve_correction_request`. It never shows relationship content. An open report shows who reported whom, the reason and the reporter's note, never what was reported. An audit entry about a closed case names the person who sent it, never the person it is about, because `target_user_id` is what the data export follows. A new report or correction request pushes every admin through `alertAdminsOfNewCase` (`lib/adminAlerts.ts`), and that push names only the kind of case.
- Bans: `users.banned_at` is set by `banUser` in `lib/bans.ts`, which also ends the relationship and turns off push devices. `activeUserIdForSubject` treats a banned user as signed out, so every function refuses them without its own check. `get_access_snapshot` answers `account_status: "banned"`, and the app shows the closed-account screen. Account deletion still works for a banned user. Nobody can ban themselves or an admin.
- Clerk's default session token has no provider or name claims. `delete_account` asks the Clerk Backend API for linked Apple accounts, so Apple token revocation does not depend on a claim. An optional custom claim `auth_provider` (`apple` or `google`) and the standard name claims, if added to the session token, fill `users.auth_provider` and the initial profile name. One Clerk user can link both Apple and Google. `identity:sync_sign_in_methods` (called by the app after a link or unlink) reads Clerk's linked accounts and stores `apple` in `users.auth_provider` whenever Apple is linked, otherwise `google`. Apple wins everywhere because only Apple has a revocation duty. `delete_account` asks Clerk again, and `requestAccountDeletion` upgrades a stored job to Apple when Clerk shows Apple is linked. A Clerk lookup that fails is unknown, not "no Apple": when the app sent an Apple authorization code, `delete_account` treats the account as an Apple account and revokes without the subject check. The app keeps a note on the phone until `sync_sign_in_methods` succeeded and sends it again when the app opens (`SignInMethodsServerSync`).
- In both Clerk instances, turning on "Sign-in with email" also turns on "Sign-up with email". Ticket sign-in needs the user to have an identifier, such as an email, which is why the test couple has made-up verified emails.

## Write helpers

Convex has no triggers. A table with side effects on write gets write helpers in its owning `lib/` file or module, and other code calls them instead of `ctx.db.insert`, `patch` or `delete` directly.

- Patches that write `updated_at` go through `withUpdatedAt` or `withTouch` (which also bumps `revision`). Do not hand-write `updated_at`.
- Call `assertNoPendingAccountDeletion(ctx, userId)` before writing a table that a pending account deletion guards, and `tombstoneReportTargets` before deleting a reportable row.
- Postgres ran orphan media triggers at commit time. Call the `queue*IfOrphaned` helpers after the mutation's last write to the referencing rows.
- After writing `user_devices`, call `refreshStreakAfterDeviceTimeZoneChange`. After changing `profiles.time_zone_id`, call `refreshStreakAfterProfileTimeZoneChange`. Insert daily answers only through `insertDailyAnswer`, which records the streak activity and queues the partner push. After a memory insert, call `enqueueMemoryCreatedNotification`. After a story insert, call `enqueueStoryPostedNotification`. After a widget revision insert, call `enqueueWidgetUpdateAlert`.
- Insert outbox rows only through `insertNotificationOutbox` and `insertWidgetPushOutbox`. They apply the check constraints, dedupe keys and payload safety rule, and queue the send for the row's `scheduled_for`. The safety rule is an allowlist: `NOTIFICATION_PAYLOAD_FIELDS` in `lib/notifications.ts` names every field each kind may carry, and refuses any other field and any nested object. A new payload field needs an entry there, and must never hold something a person wrote. `prepare_notification` checks the payload again before the send.
- A day that ended stays what it was for the streak. Date every together day with `dayOf` on `streakClock`, write only today or later, and call `keepVisitDays` before any write that changes a visit's dates or deletes it.
- `readCoupleStreak` is the pure streak reader for queries. `getCoupleStreakForCouple` first persists a break with `detectStreakBreak`, so call it only from a mutation. The streak cron and `applyStreakRestore` persist breaks, so `restorable_count` is stored before a restore needs it.
- Time zone math uses `Intl.DateTimeFormat` and follows the Postgres rules at daylight saving changes: a local time in a spring-forward gap uses the offset from before the gap, and an ambiguous fall-back time resolves to standard time.
- `lib/rateLimits.ts` holds every rate limit. To add one, add an entry to `LIMITS` and call `consumeRateLimit(ctx, name, userId)` first thing inside the `runClientOperation` callback, so replays are free and a refusal rolls back. It fails with `53300`, which the app retries later instead of dropping the write. Set the capacity above the backlog an offline phone sends at once. An action that calls an outside service takes from its bucket through an internal mutation before the request, as `take_sign_in_methods_sync` and `take_purchase_verification` do. `anyMutation`, `clientOperation` and `mediaLink` apply their updates in the background (`applyUpdates: "asynchronously"`), because a phone calls many of them at once and a transactional bucket makes those calls conflict on its row. A call to Apple or Clerk with the server's key also takes from a server-wide bucket (`appStoreApi`, `clerkApi` for sign-in syncs, `clerkAccountDeletion` for `delete_account`), so many accounts at their own limits cannot use up the key's quota. Account deletion has its own Clerk bucket so sign-in syncs cannot use it up, and when it is empty the deletion goes on and the queued job deletes the Clerk user. `runClientOperation` takes one from the user's `clientOperation` bucket for each new row it stores, and a replay is free.
- Every read and serve of a media asset checks `isUsableMediaAsset` (`lib/mediaAssetState.ts`). `GET /media` also refuses a couple's asset once the couple is no longer active, so a link signed before a relationship ended stops working with it.
- A chat thread's subject has one case per `conversation_threads.kind` in `lib/threadSubjects.ts`. A new kind of chat adds a link table and one case in each function there.
- A reaction target kind has an access check in `REACTION_TARGETS` (`lib/reactions.ts`). Deleting a thing's reactions and its favorites (`deleteReactionsOf`, `deleteFavoritesOfTarget`) belong in the same places, and the couple cleanup deletes a couple's reactions and favorites in `lib/relationshipCleanup.ts`.
- A topic question is a `daily_question_instances` row with `topic_collection_id` and no `couple_day_id`, so readers that start from answers must skip it (`isTopicInstance` in `dailyQuestions.ts`). Any other write to a topic's catalog tables calls `rebuildTopicCatalogs`, as `catalog:sync_catalog` does.
- A favorite kind is a name in `FAVORITE_KINDS` (`lib/validators.ts`) and one loader in `lib/favorites.ts`.
- A person's `couple_members` rows, sync events and invites are deleted when their account deletion finishes (`lib/relationshipRecords.ts`), while the couple can still be inside its 30 days. Code that needs both people of an ended couple reads the pair with `pairPartnerOf` (`lib/access.ts`), as the ended notice, reporting, blocking, restore and the couple cleanup do.
- A block has no revoked state. `unblock_pair` deletes the row, and so does the account deletion of either person, and `hasRelationshipBlock` asks whether one exists.
- Close a report through `moderation:apply_report_moderation_action`, with `dismiss` when nothing needs doing. It sets `resolved_at`, which the three-year cleanup counts from, and gives the snapshot its 180 days.
- `lib/dataExportRegistry.ts` needs an entry for every new table (see [docs/function-contracts.md](docs/function-contracts.md#data-export)).
- `lib/search.ts` holds the content search's text rules. Search indexes find candidates by word prefix, and code applies the access rules the app's own screens apply, so a new searchable thing needs both.

## Tests

The root [Testing](../AGENTS.md#testing) rules say when a change needs a test.

- Test helpers live in `convex/test.setup.ts`. The two dots in test file names keep Convex from bundling them.
- For time-dependent code use `vi.useFakeTimers({ toFake: ["Date"] })` and `vi.setSystemTime(...)`. End tests that queue a push with `await t.finishAllScheduledFunctions(vi.runAllTimers)`. Tests have no APNs keys, so queued pushes stay unsent. `deliverDuePushes(t)` in `push.testing.ts` runs the send-time checks on the due rows and marks the ones that pass as sent. `pushQueue.test.ts` mocks `sendWithEnvironmentFallback` to test real sends, retries included.
- A test that drives a workpool job uses `vi.useFakeTimers()` with every timer faked, then `await t.finishAllScheduledFunctions(vi.runAllTimers)`. The pool waits on timers between steps, and with only `Date` faked its loop keeps polling and never goes idle. Pass a higher `maxIterations` (the second argument) when a test runs out every retry.
- A test that waits for a presence timeout (a game screen or typing that stopped its heartbeats) calls `vi.useFakeTimers()` before the first heartbeat, then `await t.finishAllScheduledFunctions(vi.runAllTimers)`. The component's disconnect worker sleeps on a scheduled function, and one scheduled while only `Date` was faked waits on the real clock.

## Commands

Run from `backend/`: `npm run typecheck`, `npm test`, and `npx convex run <module>:<function> '<json args>'`. `npx convex dev` pushes to the deployment in `.env.local`. To test a branch on a simulator, use `scripts/local-backend` instead.

Commands against `api.paeonia.no` need `CONVEX_SELF_HOSTED_URL` and `CONVEX_SELF_HOSTED_ADMIN_KEY` in the shell environment, never in a committed file.

