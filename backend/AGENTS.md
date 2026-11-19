# Backend agent guidance

Paeonia's backend is a self-hosted Convex deployment.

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
- `lib/rateLimits.ts` holds every rate limit. To add one, add an entry to `LIMITS` and call `consumeRateLimit(ctx, name, userId)` first thing inside the `runClientOperation` callback, so replays are free and a refusal rolls back. It fails with `53300`, which the app retries later instead of dropping the write. Set the capacity above the backlog an offline phone sends at once. An action that calls an outside service takes from its bucket through an internal mutation before the request, as `take_sign_in_methods_sync` and `take_purchase_verification` do.
- Every read and serve of a media asset checks `isUsableMediaAsset` (`lib/mediaAssetState.ts`). `GET /media` also refuses a couple's asset once the couple is no longer active, so a link signed before a relationship ended stops working with it.
- A chat thread's subject has one case per `conversation_threads.kind` in `lib/threadSubjects.ts`. A new kind of chat adds a link table and one case in each function there.
- A reaction target kind has an access check in `REACTION_TARGETS` (`lib/reactions.ts`). Deleting a thing's reactions and its favorites (`deleteReactionsOf`, `deleteFavoritesOfTarget`) belong in the same places, and the couple cleanup uses `deleteCoupleReactions` and `deleteCoupleFavorites`.
- A topic question is a `daily_question_instances` row with `topic_collection_id` and no `couple_day_id`, so readers that start from answers must skip it (`isTopicInstance` in `dailyQuestions.ts`). Any other write to a topic's catalog tables calls `rebuildTopicCatalogs`, as `catalog:sync_catalog` does.
- A favorite kind is a name in `FAVORITE_KINDS` (`lib/validators.ts`) and one loader in `lib/favorites.ts`.
- A person's `couple_members` rows, sync events and invites are deleted when their account deletion finishes (`lib/relationshipRecords.ts`), while the couple can still be inside its 30 days. Code that needs both people of an ended couple reads the pair with `pairPartnerOf` (`lib/access.ts`), as the ended notice, reporting, blocking, restore and the couple cleanup do.
- A block has no revoked state. `unblock_pair` deletes the row, and so does the account deletion of either person, and `hasRelationshipBlock` asks whether one exists.
- Close a report through `moderation:apply_report_moderation_action`, with `dismiss` when nothing needs doing. It sets `resolved_at`, which the three-year cleanup counts from, and gives the snapshot its 180 days.
- `lib/dataExportRegistry.ts` needs an entry for every new table (see Data export).
- `lib/search.ts` holds the content search's text rules. Search indexes find candidates by word prefix, and code applies the access rules the app's own screens apply, so a new searchable thing needs both.

## Tests

The root [Testing](../AGENTS.md#testing) rules say when a change needs a test.

- Test helpers live in `convex/test.setup.ts`. The two dots in test file names keep Convex from bundling them.
- For time-dependent code use `vi.useFakeTimers({ toFake: ["Date"] })` and `vi.setSystemTime(...)`. End tests that queue a push with `await t.finishAllScheduledFunctions(vi.runAllTimers)`. Tests have no APNs keys, so queued pushes stay unsent. `deliverDuePushes(t)` in `push.testing.ts` runs the send-time checks on the due rows and marks the ones that pass as sent. `pushQueue.test.ts` mocks `sendWithEnvironmentFallback` to test real sends, retries included.
- A test that drives a workpool job uses `vi.useFakeTimers()` with every timer faked, then `await t.finishAllScheduledFunctions(vi.runAllTimers)`. The pool waits on timers between steps, and with only `Date` faked its loop keeps polling and never goes idle. Pass a higher `maxIterations` (the second argument) when a test runs out every retry.
- A test that waits for a presence timeout (a game screen or typing that stopped its heartbeats) calls `vi.useFakeTimers()` before the first heartbeat, then `await t.finishAllScheduledFunctions(vi.runAllTimers)`. The component's disconnect worker sleeps on a scheduled function, and one scheduled while only `Date` was faked waits on the real clock.

## Client operations

Local-first writes from iOS carry `p_client_operation_id`, `p_client_id`, `p_client_sequence`, and `p_local_created_at`. Wrap them with `runClientOperation` from `lib/clientOperations.ts`. Where a late retry must not overwrite a newer write from the same phone, also check `isSupersededClientOperation`. It returns the stored response when the same operation already succeeded, fails with `23505 client operation replay hash mismatch` when the request differs, and stores the new response otherwise. The request hash is the `sha256Hex` of a stable JSON encoding of the request fields the SQL function hashed.

The stored response stays in `client_operations` for 30 days (`retention.ts`, which also holds the three-year and five-year limits the privacy policy names for reports, privacy requests and purchase records, and the end of every other kept record), whatever happens to the row it describes. Never return something from the callback that must not outlive its row, such as a position. `location:update_latest_partner_location` writes no operation row for that reason: the newest capture time wins, and a retry is recognised by the `client_operation_id` on the stored location.

## Media storage

- Files live in Convex file storage. `media_assets` keeps its SQL columns, and `storage_id` holds the `Id<"_storage">` once the upload finishes.
- `create_pending_media_upload` returns the SQL reservation fields plus `upload_url` from `ctx.storage.generateUploadUrl()`. The app POSTs the bytes there and passes the returned `storageId` to `finalize_media_upload` as `p_storage_id`. Finalize checks size and content type against `ctx.db.system.get(storageId)` before accepting.
- Convex storage URLs never expire, so do not hand them out. `get_media_signed_url` returns the SQL function's rows, each with an added `signed_url` string. The SQL version returned only the authorized bucket and path, and the app then asked Supabase Storage to sign it. `signed_url` points to the `GET /media` HTTP action with `asset`, `exp`, and an HMAC-SHA256 `sig` signed with the `PAEONIA_MEDIA_URL_SECRET` environment variable. The action verifies the signature and expiry, then streams the blob. Use the expiry the app asked for (`p_expires_in_seconds` or the SQL equivalent), capped at the old limit.
- Hosted origins: client API `https://api.paeonia.no` (`CONVEX_CLOUD_URL`), HTTP actions `https://actions.paeonia.no` (`CONVEX_SITE_URL`). Build signed URLs from `process.env.CONVEX_SITE_URL`.

## Partner names

A member can give their partner a nickname (`couple_members.partner_nickname`). It is private: only the member who set it reads it, and the partner is never told. A new field or function that names the partner must respect it.

- Any push title, push body, widget payload or API field that puts a partner's name in front of a viewer gets the name from `nameForViewer(ctx, viewerUserId, subjectUserId)` in `lib/partnerNames.ts`. It returns the viewer's nickname for the subject, otherwise the subject's own name, otherwise null. Use `nameAndSourceForViewer` when the client must know which one it got. `notificationAlertTitle` takes the recipient for this reason.
- Do not read `profiles.display_name` for this. `partnerNames.test.ts` reads the source of every file under `convex/` and fails when a file outside its `MAY_READ_DISPLAY_NAME` list mentions `display_name`. That list holds a reason for each file (the user's own profile, operator tools, the invite preview before a couple exists). Add a file there only when it never shows a partner's name to a partner.
- A name in an API result is a viewer-specific field, so name it for what it holds and keep the raw account name under another key (`partner_account_name`). Do not add a `display_name` key to a result for a partner.
- The nickname ends with the relationship. `endRelationshipForPair` clears it for both members, which covers leaving, blocking, reporting, bans and account deletion. The couple cleanup and purge clear it again.

## Data export

"Download my data" (`dataExport.ts`, `dataExportBuild.ts`) builds a zip of everything the signed-in person is entitled to, in the background, and tells them with a push. Read [privacy and data export](../docs/privacy-and-data-export.md) before changing it.

- `lib/dataExportRegistry.ts` is the one list of what is exported. Every table in `schema.ts` has an entry: `own` (rows with the person's id), `couple` (the couple's rows, or only the person's rows with `author`; `referencedBy` adds the partner's rows that the person's own rows point to, so an answer comes with its question), `child` (rows reached through an exported parent), or `excluded` with a reason. The type fails `npm run typecheck` for a table without an entry, and `lib/dataExportRegistry.test.ts` fails too. Add the entry in the same change as the table.
- Never put a new field or table into the export by hand. Rows are exported whole, minus `hide`. Hide secrets (tokens, hashes) and use `select` for a row that mixes the person's data with the partner's or holds a game secret.
- The export never contains what the partner wrote or uploaded. That rule is in the docs and in the README of every export (`lib/dataExportReadme.ts`), so change the three together.
- A download lives three days (`EXPORT_VALID_DAYS`). Its zip files are `_storage` blobs, so anything that sweeps storage must know `data_export_parts` and `data_export_chunks` (`media.ts` `sweepOrphanStorage` does). Account deletion deletes the person's downloads (`lib/dataExportFiles.ts`).
- Zip files are built in memory. `PAEONIA_EXPORT_PART_LIMIT_BYTES` lowers the 96 MiB limit on a server that is short of memory. Store a blob with `storeAndRecord`, so a failed record does not orphan it.

## Scheduling and push

- APNs delivery runs in Node actions (`"use node"`), because APNs requires HTTP/2. Each push has an outbox row (`notification_outbox`, `widget_push_outbox` or `live_activity_push_outbox`) that records `scheduled_for`, `sent_at`, `failed_at` and the dedupe keys. Each row is one `pushWorkpool` work item (`enqueuePush` in `lib/notifications.ts`) that runs `push:send_push` at `scheduled_for`. No cron polls the outbox.
- `send_push` re-checks the row right before it sends (`prepare_notification`, `prepare_widget_push` or `prepare_live_activity_push`), so a row queued for later is judged when it is due: the device, the notification preference, the reminder deadline, and for a payload with a `couple_id` that the recipient is still an active member. Game pushes ask `gamePushStillWanted` in `lib/gameRegistry.ts`, and a kind without an entry in `GAME_BACKENDS` is out of date. A dropped row fails with `notification target is no longer eligible` or `notification is out of date`.
- A device, VoIP, widget or Live Activity token is registered only as 20 to 4096 lowercase hex characters (`isApnsToken` in `lib/apns.ts`), because the APNs request path holds it as it is.
- A dead APNs token (410, or `BadDeviceToken` on both hosts) is not retried and the device is retired. Other failures retry with backoff, and `pushQueue:push_finished` fails the row after the last try. Without APNs keys, `send_push` logs `push delivery is not configured` and leaves the row unsent.
- `backgroundWorkpool` (`lib/backgroundWorkpool.ts`) runs at most 5 jobs at once and retries a failed action after about 1, 2, 4 and 8 minutes. Two kinds of job use it, and no cron polls for either:
  - `enqueueReportSnapshotAssets` queues one `moderation:copy_report_snapshot_asset` per snapshot asset. After 5 failed tries, `report_snapshot_copy_finished` sets `copy_status` to `copy_failed` with `last_copy_error`.
  - `requestAccountDeletion` queues `accountDeletion:delete_auth_user` to start a minute later, after `delete_account` has tried the Clerk delete itself. It gets 10 tries over about 8.5 hours. Each failed try records `last_auth_delete_error_code` and an `auth_delete_failed` event. After the last one, `auth_delete_finished` sets the job to `attention_required`. `accountDeletion:retry_account_deletion_job` queues a fresh set of tries.
- Cron work that grows with the number of users or couples runs in pages. A page of 50 streaks (`detect_streak_breaks`, `enqueue_due_streak_reminders`, `enqueue_evening_streak_reminders`) or 50 users (`enqueue_question_time_reminders`) is one mutation, and a page that is not the last schedules the next with `ctx.scheduler.runAfter(0, ...)` and the `paginate` cursor. The relationship cleanup and purge crons change at most `ROWS_PER_CHUNK` rows of one couple per mutation and schedule themselves again while a couple is still due (`lib/relationshipCleanup.ts`). A purged couple keeps its row with `purged_at` set, which takes it out of the `by_status_purged_at_delete_after` range, until the daily `prune_kept_records` deletes it with its pair (see Record retention). Game rows are still deleted in one go. Account deletion removes the person's push rows the same way, 500 per mutation one second apart (`purge_push_history`), because an account that has been used for a while has thousands. The server allows 4 MiB of writes a second in total, so a job that chains large pages with no wait fails with `Too many writes per second` and slows every other function while it runs.
- Media blob deletes and expired report snapshot deletes stay on the `cleanup-media-storage` and `cleanup-report-snapshots` crons. They delete inside a mutation, next to the live-reference check, and the pool does not retry mutations.

## Environment variables

Set them with `npx convex env set`. The names are the `process.env` reads in `convex/`. Never commit values. Non-obvious ones:

- `CLERK_DEV_JWT_ISSUER_DOMAIN` and `CLERK_DEV_SECRET_KEY` are the development Clerk instance. `api.paeonia.no` does not use them. It stores them for `scripts/local-backend`, `scripts/test-couple` and `scripts/sim-sign-in`.
- `APPLE_SIGN_IN_*` is the Sign in with Apple key that account deletion uses to revoke Apple tokens. `INVITE_CODE_PEPPER` hashes invite codes.
- `CLOUDFLARE_TURN_KEY_ID` and `CLOUDFLARE_TURN_API_TOKEN` are the Cloudflare Realtime TURN key. While they are unset, `calls:get_call_ice_servers` returns no ICE servers, and a local backend leaves them unset.
- `POSTHOG_PERSONAL_API_KEY` has only the `person:write` and `query:read` scopes on project 309819. Account deletion and turning off usage statistics use it to delete the person's data, and fail and retry while it is unset. The monthly `delete-inactive-analytics-persons` cron uses it to find people inactive for a year.
- `PAEONIA_ADMIN_CLERK_USER_IDS` is the comma-separated Clerk user ids of the admins.
- `PAEONIA_DATA_EPOCH` is optional and reads as an empty string while unset. Change it only after a restore or a hand edit of game rows (see Hosted deployment).

## Function contract notes

`convex/<module>.ts` holds the registered functions, and the path is `<module>:<name>`. Grep the module for its function list. These notes cover what the code does not make obvious.

- Subscribe to `daily:get_daily_challenge_snapshot` (by `p_couple_day_id`), not the today variant, since its rows do not depend on the clock. `streaks:get_couple_streak` ignores `p_day_key`. A one-shot caller passes a fresh value so a result cached before midnight is never served.
- `identity:launch` is the cold-launch call: it provisions the user, then returns `{ profile, access }`. It refuses accounts with a pending or finished deletion and gives a banned account the `banned` access row.
- `identity:set_notification_preference` refuses `question_time_enabled`. `identity:set_question_time_reminder` saves it.
- `location:update_location_sharing_preference` needs an entitled couple to turn sharing on and only active membership to turn it off, because the paywall's privacy settings take the consent back without a subscription. `location:get_own_location_sharing` tells that screen whether sharing is on, with the same membership check.
- A new `users` row stores `accepted_terms_version` from `TERMS_VERSION` in `lib/terms.ts`, the date of the terms the sign-in step links to. Change it with the terms' date in the marketing legal dictionaries. `scripts/check-repo-rules.mjs` compares the two.
- Access and export are not privacy requests. `dataExport:request_data_export` answers both.
- `entitlementGrants` is the one way to give or take back access without a purchase. Run `create_entitlement_grant` and `revoke_entitlement_grant` with `npx convex run`. Every kind but `lifetime` needs a future `p_expires_at`, and creating a live grant again returns it with `created: false`.
- `admin:operator_ban_user` and `operator_unban_user` are the operator commands for bans. The breach-notice commands are under Breach notice.
- `admin:operator_inbox` lists what waits for the operator and nothing in the app finishes by itself: reports nobody resolved, correction requests nobody answered, and account deletions that ran out of tries. It returns a count, the oldest and newest time and a few ids for each, and the watchdog on `one-s` emails when an answer changes. Clear an item with `npx convex run`: `moderation:apply_report_moderation_action` for a report (`p_action_kind` `dismiss` when nothing needs doing), `admin:operator_resolve_correction_request` for a correction request, whose `p_message` the person reads in the app (the audit log names the operator, and the request's events, which the person can export, do not), and `accountDeletion:retry_account_deletion_job` for a deletion. A report keeps its copy of the reported content until it is resolved and for 180 days after, so every report needs an answer.
- `daily:submit_daily_answer` counts an answer for the streak on the day it was written only when it reaches the server within 24 hours of then. A later one is saved the same and counts today, so a phone clock set back fills no missed day.
- An App Review code (`review:issue_review_access_code`) has the invite code shape (`INVITE_CODE_PATTERN` in `lib/inviteCodes.ts`). The reviewer enters it as an invite code, and `preview_pairing_invite` and `accept_pairing_invite` check the shape and the invite limits before they look a review code up, so guesses at review codes count as misses. `accept_pairing_invite` looks it up inside its client operation, after every argument check. A throw between the lookup and the counted refusal would rule a guess out without counting it.
- A pairing invite lasts 30 days. The server accepts an expiry up to 31 days out, so a phone clock that runs ahead still fits.
- The inviter's first-day drafts (`firstDay` module) become couple content in `accept_pairing_invite` through `materializeFirstDayDrafts`. The joining partner gets no visible pushes for it, and the inviter gets `partner_joined`.
- `accept_pairing_invite` returns `{ couple_id, refusal }`. A code that cannot be joined (unknown, used, expired, blocked, or one of the two already has a couple) comes back as `refusal` with the old error message instead of a thrown error, because a throw rolls back the counted attempt and would let one account guess every code. The app's gateway turns it back into a server error. With `p_restore` it asks to bring back the pair's ended couple, and `couple_id` is null while the inviter decides with `answer_relationship_restore` (`lib/relationshipRestore.ts`). Only a couple that a partner left (`couples.end_reason` `user_left`) comes back, before `delete_after` and before `cleanup_started_at`. A reopened couple is `active` again, so the cleanup and purge crons never select it. The answer names the requester the app showed (`p_requester_user_id`), and a pending request that still stands (`standingRestoreRequest`) keeps every other joiner off the invite. The access snapshot's `restore_request` carries the requester's profile photo, and the person asked may read that photo only while the request stands (`isAskedToRestoreBy` in `canReadMediaAsset`). A restored couple keeps its id. Its members keep `first_day_finished_at`, and a member who never finished the first day gets it set, because the restore brings back what the first day made. Each member gets `reunion_celebration_due_at`, and the app plays the pairing celebration once as a reunion until `relationship:mark_reunion_celebration_seen` clears it. The inviter's first-day drafts go onto its next free days. `get_relationship_sync_events` leaves out a couple's `relationship_ended` once a later `relationship_started` of the same couple and person exists.
- `relationship.ts` holds the always-subscribed `get_relationship_sync_events`. Its jobs live in `relationshipJobs.ts` to keep that import graph small. `gameHooks.ts` and `dataExportStatus.ts` split off for the same reason.
- `get_memories` pages by the memory's `updated_at` and id. A note or photo change moves `updated_at` without a revision bump (`touchMemoryForSync`).
- `topics:set_private_topics_consent` saves a person's yes to answering private topics (`question_collections.private`), or takes it back and deletes what they wrote there (`lib/privateTopics.ts`). Taking it back needs no couple or subscription, and `topics:get_own_private_topics_consent` tells the paywall's privacy sheet whether there is a yes to take back. `submit_topic_answer` fails with `23514 private topics consent is required` without the yes, and the iOS send queue puts that answer back in the composer.
- Favorites are private to the user. `set_favorite` sets the given value, so a retry changes nothing, and taking a star back always works.
- The iOS app matches the purchase action errors `purchase_linked_to_another_account` and `no_streak_to_restore`, and treats every other failure as a payment that Apple took but the server has not confirmed yet.
- The three public actions `access:verify_purchase`, `access:redeem_streak_restore` and `identity:delete_account` use camelCase keys and typed `v` validators, and are not SQL ports. iOS calls them with `POST /api/action`. They fail with `fail(code, message)`, where the code names the reason. The two purchase actions also fail with `53300` once a user has asked Apple too often (`purchaseVerify` in `lib/rateLimits.ts`), which the app treats as not confirmed yet. The Apple server notification webhook is `POST /apple/server-notifications` on the HTTP actions origin.
- Call errors the app reads: `calls` fails with `P0001 call_busy`, `P0002 call_not_ringing`, `P0002 call_not_live`, `P0003 turn_unavailable` and `P0003 turn_limit_reached`. The rules of calling are in `docs/calling-plan.md`.
- A VoIP ring is sent once per callee phone with a `voip_push_token`, with no outbox row and no retry. A token APNs calls dead is cleared from its device and the device stays on for its other pushes.
- Search (`search:search_couple_content`) takes its couple from the session and fails with `42501` without an entitled couple. A new chat thread kind adds one case to `messageTarget` in `search.ts`.

## Record retention

The developer wants no record kept without an end date. A new table that holds personal data needs its end in the same change: a delete where the thing ends, or a step in `prune_kept_records` (`retention.ts`) with a test of the cutoff in `retention.test.ts`. Tell the privacy policy and the export README (`lib/dataExportReadme.ts`) when a period a person would ask about is new.

The daily `prune_kept_records` runs one page of one step per mutation, a second apart:

- Reports with their targets, snapshot, moderation actions and safety warning, three years after `resolved_at`. A report is closed by a moderation action. An admin's "Mark as handled" applies `dismiss`.
- Privacy requests three years after they closed. A finished account deletion goes with its `account_deletion_jobs` row and the `users` row the account left. Until then that row and the job stop a token from before the deletion from setting the account up again. A deletion whose Clerk delete never went through (`attention_required`) stays until an operator retries it.
- Purchase records five years after the end of the Norwegian year of the purchase.
- `admin_audit_log` after three years.
- `entitlement_grants` one year after `expires_at` or `revoked_at`. A grant is access given without a payment, so it is not a purchase record. A live lifetime grant stays.
- `pairing_invites` that are accepted, revoked or expired, with their `pairing_invite_secrets`, 30 days after `expires_at`.
- `review_access_codes` with their `review_access_sessions`, 30 days after the code expired or was revoked. A code works for 30 days and each submission mints new ones, so its review round is over by then.
- `relationship_pairs`, in pages of 25. A pair that no block, safety warning or report holds (`pairIsHeld` in `lib/relationshipRecords.ts`) loses its purged couples with their `couple_members`, `relationship_sync_events` and invites, and goes itself with its last couple.

## Breach notice

When a personal data breach puts people at high risk, GDPR Art. 34 asks that they are told without undue delay. Two operator commands reach them. Run both against `api.paeonia.no` (see Hosted deployment).

```sh
npx convex run admin:operator_send_breach_notice '{"p_notice_id":"2026-11-18-backup","p_title":"About your Paeonia data","p_body":"...","p_title_nb":"Om Paeonia-dataene dine","p_body_nb":"..."}'
npx convex run admin:operator_list_account_emails
```

- `operator_send_breach_notice` queues one push per phone of every account through `notification_outbox`, 50 accounts per mutation, a second apart. It ignores the notification settings, and a phone whose language is Norwegian gets the `_nb` text when both are given. The title holds at most 200 characters and the body 1000. `p_notice_id` is a name you pick. A phone gets each notice once, so run the same command again after an error. The push has the kind `breach_notice` and opens the app. Say in the body where to read more, because the app has no screen for the notice.
- `operator_list_account_emails` asks Clerk for the email address of every account and stores nothing. Send the notice by hand from `contact@paeonia.no` with the addresses in Bcc. `without_email` counts accounts with no address at Clerk. An email also reaches people who turned notifications off, were banned, or deleted the app.

## Commands

Run from `backend/`: `npm run typecheck`, `npm test`, and `npx convex run <module>:<function> '<json args>'`. `npx convex dev` pushes to the deployment in `.env.local`. To test a branch on a simulator, use `scripts/local-backend` instead.

Commands against `api.paeonia.no` need `CONVEX_SELF_HOSTED_URL` and `CONVEX_SELF_HOSTED_ADMIN_KEY` in the shell environment, never in a committed file.

## Testing a branch on a local backend

A deploy replaces every function on `api.paeonia.no`, so a branch never deploys there, and only `main` does. Each worktree runs its own local backend instead. From the worktree root:

```sh
scripts/local-backend            # keep it running; Ctrl-C or kill stops it
scripts/local-backend --reseed   # copy api.paeonia.no's data again first
```

- It pushes this worktree's `backend/convex` on every change. The port comes from a hash of the worktree path.
- It uses the development Clerk instance, so a local backend never trusts production Clerk, and only accounts of that instance can sign in. It leaves out the APNs and Apple keys, so a local backend sends no pushes, verifies no purchases and revokes no Apple tokens.
- On the first run, or with `--reseed`, it replaces all local data with a read-only snapshot of `api.paeonia.no`, importing before it pushes the functions so the snapshot keeps the hosted table numbers. If the hosted data does not fit the branch's schema, the push fails and the script stops. Fix the schema or the data, then run it again.
- It writes the untracked `ios/local.xcconfig`, which `ios/debug.xcconfig` includes, so Debug builds of this worktree use the local backend. Delete the file to point Debug builds back at `api.paeonia.no`.
- It runs `scripts/test-couple`, which creates the test couple Shared and Panci, and `scripts/sim-sign-in` signs a simulator into them.

The data lives in `backend/.convex/` of the worktree and survives restarts. While the script runs, plain `npx convex run`, `data` and `import` from `backend/` go to the local backend, so edit local data freely. Do not set `CONVEX_SELF_HOSTED_URL` in that shell, because the CLI then targets the hosted deployment.

Live games still go through `relay.paeonia.no`. Its rooms are keyed by couple, so two worktrees that test live play with the same couple at the same time hear each other's strokes.

## Hosted deployment

There is no production yet. The hosted deployment at `api.paeonia.no` holds the developer's test data. Deploying `main` to it and editing its data for testing are pre-approved, so deploy after tests pass and say so in your summary. Deploy only from `main`, and test a branch on a local backend (see above). Schema changes do not need migrations or backfills. If old test rows block a deploy or no longer fit, delete or edit them.

The hosted Convex is self-hosted on the `one-s` server (`ssh one-s`). The stack lives in `/srv/paeonia/convex` and runs with docker compose: the Convex backend and the dashboard. Documents are SQLite in `./data`. Stored files, deployed modules, search indexes and snapshot exports and imports are in five Cloudflare R2 buckets in the EU jurisdiction, named `paeonia-convex-files`, `-modules`, `-search`, `-exports` and `-snapshot-imports`. The R2 key is in `.env` next to the compose file and can reach only those buckets. The compose file sets `STORAGE_MAX_INTERMEDIATE_PART_SIZE=5242880`. Keep it. R2 rejects a multipart upload whose parts before the last differ in size, and Convex otherwise doubles the part size from 5 MiB, so every file write or export over about 15 MiB fails with `InvalidPart`. The backend's `mem_limit` is 2560m. At 768m a burst of requests after pairing filled the cap, every request stalled for about 15 seconds while the kernel reclaimed memory, and the kernel then killed the backend. If requests stall or the backend restarts on its own, check `journalctl -k | grep oom-kill` and the container's `memory.events` before raising `APPLICATION_MAX_CONCURRENT_QUERIES`. Both containers bind to localhost, and Caddy terminates TLS.

Hosted runtime upgrades and rollback use the shared tools in `/srv/convex-runtime/source` on one-s, which Tidex shares. Its `README.md` gives the steps. The Tidex repo that tracked them is archived off the Mac, so edit the server copy and keep the previous copy as `source.<revision>`. To move to a newer Convex release, point `release.json` at the release's assets, at the startup scripts of its revision and at the official base image tagged with that revision. The hosted backend and dashboard use the pinned November 17, 2026 Convex release (`precompiled-2026-11-17-316a9b4`) with packaged jemalloc. Keep the image manifest, build source and allocator settings in recovery backups. Physical rollback must restore SQLite and its R2 objects together.

Paeonia stays self-hosted. Do not propose moving to hosted Convex unless the developer raises it or running the server clearly costs more than about 5% of revenue. Hosted Convex in the EU has no included usage and bills every call, so its cost grows with users, while the server costs a fixed $9 a month. When traffic needs more, first make reads fewer and cheaper, then move from SQLite to Postgres or MySQL in its own container. SQLite has one connection behind one lock, so raising `APPLICATION_MAX_CONCURRENT_QUERIES` does not help. The privacy policy (the marketing legal dictionaries) says the database runs in Leipzig, so any move must update it. The policy and the export README (`lib/dataExportReadme.ts`) also say that the backup is stored with Cloudflare in the EU and that Clerk, Cloudflare and PostHog are the American providers, so a new backup location or provider must update both.

`/srv/backup/paeonia-backup.sh` backs up the deployment, with its settings in `/srv/backup/paeonia.conf`. A systemd timer runs it every night at 03:25 UTC. It takes a snapshot export without files, plus a config archive with the stack's `.env`, `admin-key`, compose file, the output of `convex env list`, and the shared runtime source and image manifests. Both go to `/srv/paeonia/backups` (14 kept) and offsite to R2, where copies older than 3 days are deleted (`OFFSITE_KEEP_DAYS`). Stored files are kept once instead of in every export. `/srv/backup/paeonia-files.py add` writes the list of stored files into the export as `_storage/documents.jsonl`, from the internal query `backup:list_stored_files`, because the CLI cannot read the `_storage` system table on this deployment. It then downloads each file whose sha256 it has not seen into `/srv/paeonia/backups/files/`, named by that hash. The files go once to `r2crypt:paeonia-files/`. A file is deleted from the server when no kept export lists it, and from R2 when no export in R2 lists it, so deleted content leaves the backups within 14 days, as the privacy policy says. The export gets its `export-<stamp>.zip` name only after its files are in, so the watchdog's age check also catches a failed file step. On 2026-11-18 the nightly export was 2.5 MB and the files 74 MB (294 files, 291 after deduplication). The first run took 56 s, and a night with nothing new took 12 s.

R2's free 10 GB counts every bucket in the account. On 2026-11-18, once the copies from before encryption expire, the account holds about 2.4 GB: Tidex backups and the runtime upgrade copies in `tidex-supabase-backups` (about 1.9 GB), `paeonia-convex-modules` (217 MB, which grows with every deploy) and `paeonia-convex-files` (689 objects and 139 MB, while `_storage` lists 294 files and 74 MB). Each GB of stored files costs about 2 GB of R2, the live copy and the backup copy, so the account crosses 10 GB at about 3.8 GB of stored files. That is about 45 videos at the 80 MiB limit. The test data grew by 9 MB in the two weeks before. Another timer runs it hourly with `db-only`, which writes an export without files and keeps it on the server only (48 kept). Self-hosted Convex does not delete old export and import zips from its R2 buckets, so `paeonia-convex-exports` and `paeonia-convex-snapshot-imports` have a lifecycle rule that deletes objects after 1 day. The script uses the Convex CLI pinned in `/srv/paeonia/cli`. When `backend/package.json` moves to a new major version, update that copy too.

The offsite copies are encrypted before they leave the server, because the config archive holds the stack's `.env` and admin key. `/srv/backup/offsite.sh`, which the Paeonia, Tidex Supabase and Tidex Convex backup scripts share, copies through the rclone crypt remote `r2crypt` into `r2:tidex-supabase-backups/crypt/`, so Cloudflare stores encrypted file names and contents. The remote and its keys (a password and a salt) are in `/srv/backup/one-s-backup-crypt.env` on `one-s`, readable by root only. A second copy is on the Mac at `~/Documents/Privat/Utviklernøkler/Secrets/one-s-backup-crypt.env`. Nobody can read the offsite copies without that file, so keep both copies, and never commit or print it. Copies made before 2026-11-18 are plain files under `r2:tidex-supabase-backups/paeonia/`, and the same script deletes them as they pass 3 days. `/srv/backup/README.md` on the server covers all three backups and the Tidex restores.

`/srv/backup/watchdog.sh` runs every 5 minutes. It emails an alert when `api.paeonia.no/version` fails, when `convex-backend-1` is unhealthy, when the newest backup is too old, or when a report, a correction request or a stuck account deletion waits for the operator (it runs `admin:operator_inbox`). It also warns before the backend runs out of room: when the backend's working memory (excluding reclaimable inactive file cache) stays at or above 70% of `mem_limit` for at least 10 minutes, when it reached `mem_limit`, when the kernel killed it for memory, and when its log shows requests turned away (`Too many concurrent requests`) or timed out. A memory warning means check live working memory, allocator retention and query work before raising `mem_limit` or moving to a bigger server. jemalloc reduces retained freed memory; it does not make expensive queries cheaper. A turned-away warning without memory pressure means the concurrency limits (`APPLICATION_MAX_CONCURRENT_QUERIES` and the others) are too low.

The watchdog also runs `/srv/backup/security-watch.py`, which emails security alerts with the same mail settings (`/srv/backup/alert.env`, through `/srv/backup/send-alert`). Each run compares the server with the state the last run saved in `/var/lib/one-s-security-watch` (root only). A change sends one email, and the new state is the baseline after that. `sudo /srv/backup/security-watch.py --dry-run` prints what a run would report without sending or saving. It reports:

- An SSH login that sshd accepted from an address outside the tailnet. Agents log in through Tailscale SSH, which answers port 22 without sshd, so normal use sends nothing.
- A change to a file listed in `/srv/backup/security-watch.conf`: every `authorized_keys`, `/etc/sudoers` and `/etc/sudoers.d`, the sshd config, the stacks' `.env` files, both admin keys, the backup key file, the mail settings, the rclone config and Caddy's Cloudflare token. It compares content hash, owner and mode. When a task changes one of these, say in your summary that it sent an alert.
- A new account with a login shell, or a new member of the `sudo`, `admin`, `docker` or `root` group.
- A new listening port on a public or wildcard address. A test server on `0.0.0.0` counts, so bind it to `127.0.0.1`.
- A snapshot export or import on Paeonia that nobody announced. The backend logs every export and import request. `paeonia-backup.sh` and `scripts/local-backend` announce theirs with `/srv/backup/expect-snapshot`, which covers the next 30 minutes. Before any other `convex export` or `convex import` against `api.paeonia.no`, run `ssh one-s sudo -n /srv/backup/expect-snapshot paeonia <why>`, with the reason as a few plain words and no quotes or brackets. The announcement needs SSH to the server, so someone who only stole the admin key cannot make one.
- An address range that Cloudflare publishes and the firewall does not allow yet, checked once a day.

`/etc/one-s-guard.nft`, loaded by `one-s-guard.service`, is the firewall for the server's public interface. Ports 80 and 443 accept Cloudflare's published ranges only, and every other new TCP connection from the internet is dropped, so the origins answer only through Cloudflare. SSH listens on the tailnet only, and the T3 server is reached over the tailnet. The watchdog emails when the firewall is not loaded, and `sudo systemctl stop one-s-guard` opens everything again. Security updates install themselves (`unattended-upgrades`), without automatic reboots.

To fetch an offsite copy, load the key file into the environment and copy through `r2crypt`, then build a full snapshot zip with the export's files. `paeonia-files.py` comes from the config archive, so this works without the server. On `one-s`, as root:

```sh
set -a; . /srv/backup/one-s-backup-crypt.env; set +a
rclone lsf r2crypt:paeonia/ --s3-no-check-bucket
mkdir -p files
rclone copy r2crypt:paeonia/export-<stamp>.zip . --s3-no-check-bucket
rclone copy r2crypt:paeonia/config-<stamp>.tar.gz . --s3-no-check-bucket
tar -xzf config-<stamp>.tar.gz srv/backup/paeonia-files.py
python3 srv/backup/paeonia-files.py referenced export-<stamp>.zip > needed
rclone copy r2crypt:paeonia-files/ files/ --files-from needed --s3-no-check-bucket
python3 srv/backup/paeonia-files.py assemble export-<stamp>.zip files full-<stamp>.zip
```

`assemble` checks the size and sha256 of every file against the export's list. For a copy on the server, skip the three downloads and pass `/srv/paeonia/backups/files` as the files directory. An hourly export has no file list, so a restore from one has no files. Nightly exports from before 2026-11-18 22:00 UTC hold their files and need no assembly.

After losing the server, run the same commands on a new machine with the Mac's copy of the key file. That machine also needs rclone and a remote named `r2`. Make an R2 API token that can read the bucket `tidex-supabase-backups` in the Cloudflare dashboard, then run `rclone config create r2 s3 provider=Cloudflare acl=private endpoint=<endpoint> access_key_id=<id> secret_access_key=<secret>`. The comments in the key file give the endpoint. The newest 14 nightly copies are also in `/srv/paeonia/backups` on the server, unencrypted.

To restore, stop the stack, move `./data` aside and start the stack again, so the backend starts empty with the same instance secret and admin key. Then run `convex env set --force --from-file convex.env` with the file from the config archive, deploy `main` with `scripts/deploy-backend`, and run `convex import --replace-all -y <full.zip>`. Last, run `convex env set PAEONIA_DATA_EPOCH "$(uuidgen)"`. Phones keep their own copy of a game when the server's copy has a lower version, so without a new epoch they hold on to games the restore rolled back. Run the CLI from `/srv/paeonia/cli` on the server, with `CONVEX_SELF_HOSTED_URL=http://127.0.0.1:3210` and the admin key. Switching between local and S3 storage follows the same steps.

The restore drill on 2026-11-18 took the newest nightly from R2 into a throwaway backend on the Mac and left `api.paeonia.no` alone. The backend was a fresh `convex dev --local-cloud-port 3900` in an empty `backend/.convex` of a worktree, with `CLERK_JWT_ISSUER_DOMAIN` set to a dummy so the functions could be pushed. It ran once before the new layout and once after:

| Step | Before, export with files | After, export plus files |
|---|---|---|
| Fetch and decrypt from R2 on one-s | 2.2 s (75 MB) | 1.0 s for the export and config, 16.4 s for 291 files (71 MB) |
| Assemble the full zip | none | 0.5 s, every sha256 checked |
| Copy to the Mac over Tailscale | 77 s | 69 s |
| Start an empty backend, push functions | 5 s, no push | 8 s and 6 s |
| `convex import --replace-all` | 21 s | 22 s |
| Re-export with files and compare | 6 s | 5 s |

Each run passed the same checks. Every table had the row count of the source export, and every document matched by `_id`. Every stored file in the restored backend's export matched the size and sha256 in the source's `_storage` list: 264 files and 8,620 rows before, 294 files and 9,130 rows after. All rows of `couples`, `memories` and `users`, read back with `convex data`, were identical to the source. Ten stored files downloaded from the restored backend's `/api/storage/` matched in size and sha256, the two largest among them. A test of the documented order, functions first and then the import, took 58 s for the same zip and also passed. To repeat the drill, take these steps and delete the throwaway backend's `.convex` directory and the copies afterwards.

Agents have docker access on `one-s` through passwordless `sudo`. The `administrator` user is not in the `docker` group, so plain `docker` fails with "permission denied". Use `sudo -n docker ...`. The containers are `convex-backend-1` and `convex-dashboard-1`. To read backend logs, for example to find the cause of a `Server Error` with a request id, run `ssh one-s 'sudo -n docker logs --since 30m convex-backend-1'`.

The origins (`api.`, `actions.`, `convex.paeonia.no`) are listed in the root `AGENTS.md`.

The admin key is in `/srv/paeonia/convex/admin-key` on `one-s` (owner-only). Never commit it, paste it into a file in the repository, or print it into logs.

Deploy with `scripts/deploy-backend` from the repository root of a clean checkout of local `main`. It deploys Convex to `api.paeonia.no` and then the relay (`relay/`) with `npx wrangler deploy`. It refuses any other commit and holds the hosted-backend lock from `scripts/lock` while it deploys.

`backend/.env.local` sets `CONVEX_DEPLOYMENT` for local development. The CLI refuses to run when that variable is set next to `CONVEX_SELF_HOSTED_URL`, so add `CONVEX_DEPLOYMENT=` (empty) to hosted commands when the file exists.

Operator functions (`internalMutation`/`internalQuery`/`internalAction`) run with the same two variables and `npx convex run <module>:<function> '<json args>'`. The App Review scripts `ios/Scripts/mint-review-codes.mjs` and `revoke-review-codes.mjs` use this path.

To run a public function as a user, add `--identity '{"subject":"<clerk user id>"}'` to `npx convex run`.

To hand-edit hosted rows for testing, export the table with `npx convex data <table> --format jsonLines`, keep that file as a backup, edit the rows, and load them back with `npx convex import --table <table> --replace -y <file>.jsonl`. Announce the import first with `ssh one-s sudo -n /srv/backup/expect-snapshot paeonia <why>`, or the server emails a security alert. The import keeps `_id` and `_creationTime`. `--replace` swaps out the whole table, so the file must hold every row. `npx convex run _system/frontend/patchDocumentsFields` fails with a server error on this deployment. After you delete game rows or roll them back, set a new `PAEONIA_DATA_EPOCH` the same way, or the phones keep showing the old games.

A deploy that adds a required field to an existing table fails when old rows lack it, and changes nothing. The old schema also rejects rows that already carry the field, so you can't fix the rows first. Find every affected table at once by diffing `schema.ts` for fields added without `v.optional`. Then, for each table:

1. Announce the work with `ssh one-s sudo -n /srv/backup/expect-snapshot paeonia <why>`, and again when a later step starts more than 30 minutes after. Export a snapshot with `npx convex export` to `~/paeonia-backups/`.
2. Fill in the field in the table's `documents.jsonl`, without `_id` and `_creationTime`.
3. Empty the table with `npx convex import --table <table> --replace` from an empty file.
4. Deploy with `scripts/deploy-backend`.
5. Load the edited rows back with `--replace`.

A failed deploy regenerates `convex/_generated/api.d.ts`. Commit it before you retry, because `scripts/deploy-backend` refuses a dirty `backend/`.

The repo runs on the Node major in `.node-version`, and CI reads the same file. The scripts that call the Convex CLI put Homebrew's `/opt/homebrew/opt/node@<that major>/bin` first on PATH. A local backend runs `"use node"` actions with the `node` on PATH and accepts Node 22, 24 or 26.

Keep server access to what the task needs. Do not change the docker stack, Caddy, or the server itself unless the task asks for it.

PostHog usage statistics are in the EU project 309819. `posthog-cli` on this Mac is signed in to it. Run HogQL with `posthog-cli --host https://eu.posthog.com api call execute-sql '{"query":"...","context":"..."}'` and read settings with `project-get`. `project-settings-update` and `cdp-functions-partial-update` need `--confirm`, and project updates need `"id":"309819"`. The iOS SDK also obeys the project's server switches: it skips the crash handler unless `autocapture_exceptions_opt_in` is on. The app reads them from `https://eu-assets.i.posthog.com/array/<project key>/config`.

## Games

Each game's design is in `docs/games/<game>.md`, and `docs/games-plan.md` holds the Games tab plan. `GAME_KINDS` in `lib/validators.ts` lists the kinds, and the shared functions in `games.ts` accept every one. Function arguments and results are documented in the comments of `convex/games.ts` and `convex/drawAndGuess.ts`. `backend/scripts/<game>/play.mjs` plays the partner from the command line for the games that have one.

A new game adds its entries at these points and edits no other game:

- Its own `convex/<game>.ts` and `lib/<game>.ts`, with its tables in `schema.ts`. `lib/games.ts` holds what every game shares and never imports a game or the registry.
- `GAME_BACKENDS` in `lib/gameRegistry.ts`: `pushStillWanted`, `deleteCoupleRows`, and optionally `sendDueTurnReminders` and `onLanguageChanged`.
- `GAME_PUSH_COPY` in `lib/notificationCopy.ts`: the lock-screen name and wording of its pushes.
- `ALLOWED_CHANNELS` in `relay/src/ticket.ts` and `GameKind` in Swift: the same kinds as `GAME_KINDS` (the relay adds `call`). `scripts/check-repo-rules.mjs` checks both.

Rules every game follows:

- Every game function needs an active, entitled couple member (`canAccessCoupleContent`). Writes also refuse a user whose account deletion is pending.
- Functions the app may retry offline use `runClientOperation`. A game with a hidden secret (a word, a spot) returns it to the other partner only once the round is revealed or guessed. Draw and Guess is the exception: the guesser's phone gets the word, because it builds the letter tiles and picks the hint letters from it (`docs/games/draw-and-guess.md`).
- Games never write to `memories`. Favorites of game items are deleted with the couple's other favorites (`deleteCoupleFavorites`), not by `deleteCoupleGameRows`.
- Presence (who has the app, a game screen, the drawing or a chat open, and who is typing) lives in the presence component (`appRoom`, `gameRoom`, `drawingRoom`, `chatOpenRoom`, `chatTypingRoom` in `lib/presence.ts`). The app heartbeat (`set_app_presence`) also joins or leaves the drawing room, as `p_drawing` says. Chat rooms carry the chat's kind and then its game kind or subject id (`ChatPlace` in `lib/threadSubjects.ts`, the fields a thread row names its subject with), so `placesInApp` can read back where a partner is. `appPresence:get_partner_presence` returns nobody unless both partners have `profiles.shows_presence` on (missing means on). Game rooms are one per couple and kind. A game room marks a user offline 60 seconds after the last heartbeat and the app and drawing rooms 30 seconds after, so readers need no clock read or cron. Presence and chat typing callers check couple access first and build the room from the couple id, so a client never names a room or a user. `endRelationshipForPair` removes the couple's rooms, and account deletion removes whatever the user still has.
- Game pushes use the kinds `game_turn_ready`, `game_result`, `game_invite` and `game_turn_reminder`, all following `games_enabled`. The payload never carries the word, a drawing, or written content. `step` is a fixed token the game picks, never content. Turn and result pushes are skipped while the recipient has that game open (`isGamePresent`), and wait while the recipient's game Live Activity says "Your turn" for that game (`activitySaysYourTurn` in `lib/liveActivities.ts`). During an active call, any running game Live Activity ends, none starts, and `enqueueGamePush` skips `delay_ms` so game pushes go out immediately. The title and body come from `GAME_PUSH_COPY`. A kind without an entry gets the title "Paeonia".
- A turn that counts for the streak is a `game_turn_completed` activity with a dedupe key naming the round (and the user, where both partners act).
- `get_games_overview` reads waits only from game backends with saved hidden keys, through `gameHooks:hidden_game_kinds`, so a game stays out of it unless the caller hid something.

Date reminders (`dateReminders.ts`, `lib/dateReminders.ts`) and the question time reminder (`questionTime.ts`) are cron-driven pushes. Both page 50 users per mutation, take the user's zone from `resolveMemberStreakTimeZone`, set `expires_at` to the end of the local date, and are not streak events. A calendar date has no zone, so each partner counts it on their own local date, and the two can get the push a day apart. `prepare_notification` asks `hasStartedToday` again before each send of a question time reminder, so a retry after an answer is dropped. Copy never carries a countdown title, because the words on a lock screen belong to the couple.

## Live drawing relay

`relay/` at the repository root is a Cloudflare Worker at `wss://relay.paeonia.no/canvas`. It forwards drawing and call messages between the two partners of one couple and stores nothing. Its rooms are Durable Objects in the EU jurisdiction (`env.ROOMS.jurisdiction("eu")` in `relay/src/index.ts`). A room's id depends on the jurisdiction, so changing it moves every couple to new rooms, which is harmless because a room holds nothing. The app gets a 60-second ticket from a Convex mutation that runs the usual couple access checks (`widget:create_widget_live_ticket`, `games:create_game_live_ticket` for a game channel, `calls:create_call_live_ticket` for the `call` channel), and `lib/liveTicket.ts` signs it. The Worker rejects a channel that is not in `ALLOWED_CHANNELS` in `relay/src/ticket.ts`. The connection rules (room size, socket expiry, message limit) are in `relay/src/room.ts`.

The ticket mutations return null while `PAEONIA_LIVE_RELAY_URL` or `PAEONIA_LIVE_RELAY_SECRET` is unset, and the app then draws without the relay. The Worker secret `RELAY_TICKET_SECRET` must equal `PAEONIA_LIVE_RELAY_SECRET`. To rotate it, generate one value and set it in both places (`npx wrangler secret put RELAY_TICKET_SECRET` from `relay/`, and `npx convex env set`). From `relay/`, run `npm test` and `npm run typecheck`. `scripts/deploy-backend` deploys the relay together with Convex.

### Map proxy

The same Worker answers `https://relay.paeonia.no/map/...` (`relay/src/map.ts`). The Us tab's MapLibre map loads its style, tile list, vector tiles, glyphs and sprites from OpenFreeMap through it, because Paeonia has no agreement with OpenFreeMap and Cloudflare is already a processor. It is a route on the relay Worker and not a Worker of its own, so it needs no second domain, secret or deploy step.

- `RESOURCES` in `map.ts` is the allowlist. Each entry has the pattern of one kind of path and how long the edge cache and the phone keep it. The Worker answers 404 for any other path without asking OpenFreeMap, and 405 for any method but GET. To use another OpenFreeMap style or source, add its path there.
- The Worker builds each upstream request from the path alone. It forwards no header, cookie or query string from the phone, and Cloudflare sets `CF-Connecting-IP` to its own address on a request from a Worker to another Cloudflare zone, which OpenFreeMap is.
- The Worker rewrites every URL in the style and the tile list to the origin the phone asked. A style that names another host, or a kind of source the Worker does not rewrite, gets a 502, so the phone is never handed a URL outside the proxy. The app then shows the Apple Maps card, as it does when OpenFreeMap is down.
- The Worker caches a 2xx answer with the Cache API, which keeps a copy per Cloudflare data center. It returns an OpenFreeMap error with its status and body, uncached. The tile list is cached for only ten minutes, so the app's check of the map (`HomeMapTileStatus.fetchStyle`) reaches OpenFreeMap within ten minutes of an outage.
- The route takes no ticket, because MapLibre makes the requests. Anyone can load the allowlisted files through it.

To try it locally, run `npx wrangler dev --infer-origin-from-routes=false` from `relay/` and open `http://localhost:8787/map/styles/dark`. Without that flag, `wrangler dev` reports the request's origin as `relay.paeonia.no`, and the rewritten URLs point at production.
