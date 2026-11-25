# Function contract and data conventions

## How the app calls

The app subscribes to queries over the ConvexMobile WebSocket and writes the results into its local store. Writes and one-shot reads go over the HTTP API (`POST /api/mutation`, `/api/query`, `/api/action`) through the app's offline outbox. The widget extension uses HTTP only. Both use the Clerk JWT template `convex` (`scripts/ensure-clerk-jwt-template` says why its lifetime is 15 minutes).

These conventions are not a compatibility promise. Rename a function, change its arguments or reshape its result when that helps, and update the iOS caller in the same change.

## Functions

- The path is `<module>:<name>`, with snake_case names (`memories:create_memory`). Arguments are snake_case with a `p_` prefix. Accept `null` wherever an argument is optional (`v.optional(v.union(v.null(), ...))`).
- Reads are public `query` functions so the app can subscribe. A query must not depend on the clock for which rows it picks, because Convex re-runs it only when the data it read changes. Pass the day or cursor as an argument, and let a cron write time-based changes (expired entitlements, broken streaks, expired invites). Reads that must write (get-or-create, rate limits) or that sign time-limited URLs stay mutations. The app calls an `ensure` mutation such as `start_daily_challenge_snapshot` once, then subscribes to the matching query.
- Operator-only functions are `internalMutation`, `internalQuery` or `internalAction`, run with `npx convex run`.
- Errors use `fail(code, message)` from `lib/errors.ts`, with a SQLSTATE-style code. The app matches codes and message substrings such as `stale location update`, `revision conflict` and `40001`, so grep the iOS app before you change a message. `53300` means "retry later" to the app.
- The exceptions are the public actions `access:verify_purchase`, `access:redeem_streak_restore` and `identity:delete_account`. They take camelCase keys and fail with a named reason code. The app treats any purchase failure it does not match as "Apple took the payment, the server has not confirmed it yet".
- Local-first writes carry `p_client_operation_id`, `p_client_id`, `p_client_sequence` and `p_local_created_at` and run inside `runClientOperation` (`lib/clientOperations.ts`). Its stored response stays 30 days, whatever happens to the row it describes, so never return something that must not outlive its row, such as a position. `location:update_latest_partner_location` writes no operation row for that reason.

## Data

- Field names and API output are snake_case. iOS decodes them without key conversion.
- A table's own id is a lowercase uuid string field `id` with an index `by_uuid`. `by_id` is reserved by Convex. Look rows up through `lib/db.ts`, never by scanning.
- Convex enforces no foreign keys. Check existence where it matters, and do cascades and set-null in the deletion code. `schema.ts` comments say what each reference does on delete.
- A unique constraint is an index lookup before the insert in the same mutation. Mutations are serializable, so this is race-free.
- Timestamps are ISO-8601 UTC strings from `nowIso()`. Compare them as strings only when both came from `toISOString`. Dates are `YYYY-MM-DD` strings.
- An empty optional field is omitted, never stored as `null`. Patch it to `undefined` to clear it. Readers turn a missing field into `null` in output (`orNull`). Seed JSON with explicit `null`s goes through `omitNulls`.
- Every uuid argument goes through `uuidArg`, every timestamp through `timestampArg`, every date through `dateArg` (`lib/ids.ts`). iOS sends uppercase uuids and `+00:00` offsets, and Convex compares strings exactly.
- Index names are `by_<col>_<col>`, at most 64 characters. Match a missing optional field in an index with `.eq("field", undefined)`.
- Do not store derived data. Compute it in the reading function.
- Every table needs an entry in `lib/dataExportRegistry.ts` in the same change. `npm run typecheck` fails without one.
