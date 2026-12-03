# Function contract and data conventions

## Functions

- The path is `<module>:<name>`. Arguments are snake_case with a `p_` prefix. Accept `null` wherever an argument is optional (`v.optional(v.union(v.null(), ...))`).
- Reads are public `query` functions so the app can subscribe. A query must not depend on the clock for which rows it picks, because Convex re-runs it only when the data it read changes. Pass the day or cursor as an argument, and let a cron write time-based changes (expired entitlements, broken streaks, expired invites). Reads that must write (get-or-create, rate limits) or that sign time-limited URLs stay mutations. The app calls an `ensure` mutation such as `start_daily_challenge_snapshot` once, then subscribes to the matching query.
- Operator-only functions are `internalMutation`, `internalQuery` or `internalAction`, run with `npx convex run`.
- Errors use `fail(code, message)` from `lib/errors.ts`, with a SQLSTATE-style code. The app matches codes and message substrings such as `stale location update`, `revision conflict` and `40001`, so grep the iOS app before you change a message. `53300` means "retry later" to the app.
- The public actions `access:verify_purchase`, `access:redeem_streak_restore` and `identity:delete_account` are the exceptions to the argument and error rules above. The app treats any purchase failure it does not match as "Apple took the payment, the server has not confirmed it yet".
- Local-first writes run inside `runClientOperation` (`lib/clientOperations.ts`). Its stored response stays 30 days, whatever happens to the row it describes, so never return something that must not outlive its row, such as a position.

## Data

- API output is snake_case, because iOS decodes it without key conversion.
- A table's own id is a lowercase uuid string field `id`. `by_id` is reserved by Convex. Look rows up with `getByUuid` (`lib/db.ts`), which needs a `by_uuid` index, never by scanning.
- Convex enforces no foreign keys. Check existence where it matters, and do cascades and set-null in the deletion code. `schema.ts` comments say what each reference does on delete.
- A unique constraint is an index lookup before the insert in the same mutation. Mutations are serializable, so this is race-free.
- Timestamps are ISO-8601 UTC strings. Compare them as strings only when both came from `toISOString`. Dates are `YYYY-MM-DD` strings.
- Readers turn a missing field into `null` in output (`orNull`). Seed JSON with explicit `null`s goes through `omitNulls`.
- Every uuid argument goes through `uuidArg`, every timestamp through `timestampArg`, every date through `dateArg` (`lib/ids.ts`). iOS sends uppercase uuids and `+00:00` offsets, and Convex compares strings exactly.
- Index names are `by_<col>_<col>`, at most 64 characters. Match a missing optional field in an index with `.eq("field", undefined)`.
- Do not store derived data. Compute it in the reading function.
