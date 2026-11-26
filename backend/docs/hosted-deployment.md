# Hosted deployment, local backend and breach notice

Read this before deploying, editing hosted data, touching `one-s`, changing environment variables or sending a breach notice. The scripts named here explain themselves in their headers.

## Local backend

Test a branch with `scripts/local-backend` from the worktree root. While it runs, plain `npx convex run`, `data` and `import` from `backend/` reach the local backend. Do not set `CONVEX_SELF_HOSTED_URL` in that shell, because the CLI then targets `api.paeonia.no`.

Live games still go through `relay.paeonia.no`, whose rooms are keyed by couple. Two worktrees that test live play with the same couple at the same time hear each other's strokes.

## Hosted deployment

There is no production yet. The hosted deployment at `api.paeonia.no` holds the developer's test data. Deploying `main` to it and editing its data for testing are pre-approved, so deploy after tests pass and say so in your summary. Deploy only from `main`, and test a branch on a local backend (see above). Schema changes do not need migrations or backfills. If old test rows block a deploy or no longer fit, delete or edit them.

Deploy with `scripts/deploy-backend`. When `backend/.env.local` exists, add `CONVEX_DEPLOYMENT=` (empty) to any other hosted command, because the CLI refuses it next to `CONVEX_SELF_HOSTED_URL`. A failed deploy regenerates `convex/_generated/api.d.ts`. Commit it before you retry, because the script refuses a dirty `backend/`.

Run operator functions with `npx convex run <module>:<function> '<json args>'` and the two hosted variables. Add `--identity '{"subject":"<clerk user id>"}'` to run a public function as a user.

**Hand-editing rows.** Export the table with `npx convex data <table> --format jsonLines` and keep that file. Announce the import with `ssh one-s sudo -n /srv/backup/expect-snapshot paeonia <why>`, or the server emails a security alert. Load the edited file with `npx convex import --table <table> --replace -y <file>.jsonl`. `--replace` swaps the whole table, so the file must hold every row. `_system/frontend/patchDocumentsFields` fails on this deployment. After you delete or roll back game rows, set a new `PAEONIA_DATA_EPOCH`, or phones keep their newer copy of the old games.

**A new required field.** A deploy that adds a field without `v.optional` fails while old rows lack it, and the old schema rejects rows that already carry it. Diff `schema.ts` to find every such table. For each: announce, `npx convex export` to `~/paeonia-backups/`, fill the field in the table's `documents.jsonl` without `_id` and `_creationTime`, empty the table with `--replace` from an empty file, deploy, then load the edited rows with `--replace`. Announce again when a step starts more than 30 minutes after the last.

### The server

Convex is self-hosted on `one-s` (`ssh one-s`) in `/srv/paeonia/convex`, as a docker compose stack of the backend, Postgres and the dashboard. Use `sudo -n docker ...`, because `administrator` is not in the `docker` group. Read logs with `ssh one-s 'sudo -n docker logs --since 30m convex-backend-1'`. The admin key is in `/srv/paeonia/convex/admin-key`. Never commit or print it. Change the docker stack, Caddy or the server only when the task asks for it.

Settings that look odd and must stay:

- Documents are in Postgres 17 (`convex-postgres-1`, data in `/srv/paeonia/postgres`), in the database `paeonia`, which Convex names after `INSTANCE_NAME`. `POSTGRES_URL` names no database. Files, modules, search indexes and snapshots are in five R2 buckets in the EU (`paeonia-convex-files`, `-modules`, `-search`, `-exports`, `-snapshot-imports`). Paeonia moved from SQLite on 2026-11-25 with `/srv/convex-runtime/source/postgres-move.py`.
- `POSTGRES_MAX_CONNECTIONS=32` and Postgres `max_connections=64`. Convex opens up to 128 connections by default, and Postgres refuses more than 100. Convex caches prepared statements on each connection, so a pooler in transaction mode breaks it.
- One backend per database. A second backend on `paeonia`, such as a rehearsal pointed at it, takes the lease from the live one. `postgres-move.py rehearse-up` runs its own Postgres on an internal network.
- Postgres runs as uid 70 (`user: "70:70"`), which owns `/srv/paeonia/postgres`. The image's own uid 999 is a login account on this host. A new, empty data directory must be chowned to 70:70.
- `log_parameter_max_length=0`. Statements slower than a second are logged, and their parameters would put document contents in journald.
- `DOCUMENT_RETENTION_DELAY` and `SCHEDULED_JOB_RETENTION` only go up. Lowering retention and raising it again can wedge the retention worker for good (convex-backend issues #358 and #557).
- `STORAGE_MAX_INTERMEDIATE_PART_SIZE=5242880`. R2 rejects multipart uploads whose parts differ in size, and without it every file or export over about 15 MiB fails with `InvalidPart`.
- `mem_limit: 2560m`. At 768m a burst after pairing stalled every request for 15 seconds and the kernel killed the backend. If requests stall, check `journalctl -k | grep oom-kill` and the container's `memory.events` before raising `APPLICATION_MAX_CONCURRENT_QUERIES`. Postgres has its own `mem_limit: 1g`.
- `mem_reservation: 1536m` sets `memory.low`, so the kernel reclaims other processes' memory before the backend's. On 2026-11-25 diagnostic containers squeezed the host, the backend's file cache fell from 631 MiB to 10 MiB, and every function in the next login burst timed out. Give one-off containers on this host their own `--memory` limit.
- `MAX_UDF_EXECUTION=10000` (default 1000). The backend keeps only the latest function log entries in memory, and the watchdog's timeout check reads them.
- `SCHEDULED_JOB_RETENTION=3600` (default a week). Convex deletes finished scheduled jobs with a scan of every finished job. On 2026-11-25, still on SQLite, the rate limiter's background worker had left 270,000 jobs, and the scan stalled the backend for 3 s several times a minute.
- The containers log to journald, which deletes logs after 30 days, as the privacy policy says. Caddy writes no access log.

Runtime upgrades and rollback use `/srv/convex-runtime/source` on the server, shared with Tidex. Its `README.md` has the steps. Edit the server copy and keep the previous one as `source.<revision>`. The Tidex checkout's `backend/ops/convex-runtime/` is an older copy. Paeonia runs the stable `precompiled-2026-11-21-cf39368` with packaged jemalloc (since 2026-11-26); Tidex stays on its own pin. `upgrade.py` stops Postgres and copies its data directory into the checkpoint, and a physical rollback restores that copy and the R2 objects together. For the rehearsal, `prepare.py` dumps Paeonia's Postgres before it copies the buckets, and `rehearse.py` restores the dump into a Postgres of its own for each stage, so the new engine opens a copy of the live database in place and the rollback starts from the dump again. `prune-upgrade-copies.sh` deletes Paeonia's checkpoints and rehearsal copies after `UPGRADE_KEEP_DAYS=10`: a cold copy holds deleted revisions up to 2 days old, its bucket copies hold orphans up to about 3 days old, and the nightly prune can run a day late.

Through 2026-12-01 UTC (the day before `PRUNE_R2_FROM`), the move to Postgres can be undone with `sudo python3 /srv/convex-runtime/source/postgres-move.py rollback`. It brings back the SQLite file, compose file, `.env` and backup tools from `/srv/convex-runtime/checkpoints/20261125-211450-postgres-move-paeonia`, and moves the Postgres data and dumps into that checkpoint. Everything written since the move is lost, so set a new `PAEONIA_DATA_EPOCH` after it and run `accountDeletion:reconcile_deleted_clerk_users` as after a restore. From 2026-12-02 the R2 orphan sweep deletes the objects only SQLite names, and the command refuses. `prune-upgrade-copies.sh` deletes the checkpoint 10 days after the move.

Paeonia stays self-hosted. Do not propose hosted Convex unless the developer raises it or the server costs more than about 5% of revenue. Hosted Convex in the EU bills every call, while the server is a fixed $9 a month. When traffic needs more, first make reads fewer and cheaper. The privacy policy (marketing legal dictionaries) and the export README (`lib/dataExportReadme.ts`) name Leipzig, the Cloudflare EU backup, and Clerk, Cloudflare and PostHog as the American providers. A move or a new provider updates both.

### Backups

`/srv/backup/paeonia-backup.sh` runs nightly at 03:25 UTC and hourly with `db-only`. `/srv/backup/README.md` on the server covers the details and the restore. Decisions behind it:

- Exports carry no files. Files are kept once, by sha256, in `/srv/paeonia/backups/files/` and `r2crypt:paeonia-files/`, from the internal query `backup:list_stored_files`, because the CLI cannot read `_storage` here. "Download my data" zips are left out, since each repackages files the backup already holds.
- 14 nightlies stay on the server, 3 days offsite, 48 hourlies on the server only. Deleted content leaves the backups within 14 days, as the privacy policy says.
- Each nightly also writes `postgres-<stamp>.dump` (`pg_dump -Fc`) right after the export and keeps it on the server only. A failed dump lets the offsite copy and the cleanups run and fails the run at the end. It keeps what an export cannot, pending scheduled jobs and component state, but restores only into the same Convex runtime, and only while R2 still holds the files and search pieces it names. The orphan sweep deletes those about 3 days after the database lets go of them, so `PG_DUMP_KEEP=2`.
- Offsite copies are encrypted through the rclone crypt remote `r2crypt`, because the config archive holds `.env` and the admin key. The key file is `/srv/backup/one-s-backup-crypt.env` (root only) and `~/Documents/Privat/Utviklernøkler/Secrets/one-s-backup-crypt.env` on the Mac. Without it nobody can read the offsite copies. Never commit or print it.
- Self-hosted Convex's `ctx.storage.delete` removes the `_storage` row but never the R2 object. `/srv/backup/prune-r2-orphans.py --apply`, run last each night, deletes objects in `paeonia-convex-files` and `paeonia-convex-search` that no document revision in Postgres names, so a deleted file leaves R2 about 3 days later. It refuses to delete unless the backend's `POSTGRES_URL` points at the stack's `postgres` service. The exports and snapshot-imports buckets have a 1-day lifecycle rule for the same reason.
- R2's free 10 GB covers every bucket in the account. Each GB of stored files costs about 2 GB of R2, so the account fills at about 3.8 GB of stored files, about 45 videos at the 80 MiB limit (measured 2026-11-21).
- The backup uses the CLI pinned in `/srv/paeonia/cli`. Update it when `backend/package.json` moves to a new Convex major.

**Restore.** Stop the stack, move `/srv/paeonia/postgres` aside, create it empty (mode 700, owned by 70:70) and start the stack again, so Convex starts on an empty database with the same instance secret and admin key from `./data/credentials`. Then `convex env set --force --from-file convex.env` from the config archive, deploy `main` with `scripts/deploy-backend`, and `convex import --replace-all -y <full.zip>` (assemble it with `paeonia-files.py` from the config archive, which leaves out `_components/`: imported component state names scheduled jobs an export never carries, and a workpool whose batch worker says it is running never runs again). Set a new `PAEONIA_DATA_EPOCH`, or phones keep games the restore rolled back. Then run `accountDeletion:reconcile_deleted_clerk_users`, and again with `'{"apply":true}'`, to delete accounts deleted after the backup. A restore also drops every queued workpool job, so an unfinished `account_deletion_jobs` row or a `queued` `analytics_deletions` row never finishes and nothing alerts. Until a re-queue step exists (`TODO.md`), check both tables after a restore. The retry functions take only `attention_required` rows, so set each stuck row's `status` to `attention_required` (see hand-editing rows above), then run `accountDeletion:retry_account_deletion_job '{"p_job_id":"<id>"}'` or `analytics:retry_analytics_deletions`. On the server, run the CLI from `/srv/paeonia/cli` with `CONVEX_SELF_HOSTED_URL=http://127.0.0.1:3210`. The drill on 2026-11-18 restored the newest nightly into a throwaway local backend in about 3 minutes with every row and file matching.

**Restore a dump** (the newest two nights, same runtime): stop `backend` and `dashboard` and leave `postgres` up, then in `convex-postgres-1` run `dropdb -U convex paeonia`, `createdb -U convex paeonia` and `pg_restore -U convex -d paeonia --no-owner --exit-on-error` with the dump on stdin, and start the stack. The dump also holds the deployed code and env vars of its night, so deploy `main` and compare `convex env list` with the newest config archive. Set a new `PAEONIA_DATA_EPOCH` and run the deleted-account reconciliation as for an export. The drill on 2026-11-25 restored a nightly dump into a throwaway Postgres with every revision matching the live database up to the dump's time.

### Watchdog and security alerts

`/srv/backup/watchdog.sh` runs every 5 minutes for Tidex and Paeonia and emails on: `api.paeonia.no/version` failing, an unhealthy backend or Postgres, a Postgres process killed or a crash restart in its log, a storage error in the backend log (`out_of_retention`, `Write failed. Unsure if transaction committed`, `Lease Lost`), an old backup, anything waiting in `admin:operator_inbox`, memory pressure, out-of-memory events, turned-away requests and function timeouts. A timeout (`Function execution timed out`) shows only in the function log behind `npx convex logs`, never in `docker logs`, so the watchdog reads `/api/stream_function_logs` with the admin key. A failed nightly emails at once. Read the lines after `PROBLEMS:` in `sudo journalctl -u supabase-watchdog.service` to find the failing check.

It also runs `/srv/backup/security-watch.py` (`--dry-run` previews), which emails once per change. What matters for agents:

- A change to a watched file (`/srv/backup/security-watch.conf`: `authorized_keys`, sudoers, sshd config, the stacks' `.env` files, admin keys, the backup key, mail settings, rclone config, Caddy's token) sends an alert. Say so in your summary when a task changes one.
- A new listening port on a public or wildcard address sends an alert. Bind test servers to `127.0.0.1`.
- An unannounced snapshot export or import sends an alert. Before any `convex export` or `convex import` against `api.paeonia.no`, run `ssh one-s sudo -n /srv/backup/expect-snapshot paeonia <why>`, with a few plain words and no quotes or brackets. It covers 30 minutes.

The firewall (`/etc/one-s-guard.nft`) lets only Cloudflare reach ports 80 and 443. SSH and the T3 server are on the tailnet only. `sudo systemctl stop one-s-guard` opens everything.

### Hosted origins

- `https://api.paeonia.no`: Convex client API. Use it for all hosted client configuration.
- `https://actions.paeonia.no`: Convex HTTP actions, which serve `GET /media` and `POST /apple/server-notifications`.
- `https://convex.paeonia.no`: the dashboard, tailnet only.
- `wss://relay.paeonia.no/canvas` and `https://relay.paeonia.no/map`: the drawing relay and the map proxy, one Cloudflare Worker (`relay/`).

### PostHog

Usage statistics are in EU project 309819, and `posthog-cli` on this Mac is signed in to it. Run HogQL with `posthog-cli --host https://eu.posthog.com api call execute-sql '{"query":"...","context":"..."}'`. `project-settings-update` and `cdp-functions-partial-update` need `--confirm`, and project updates need `"id":"309819"`. The iOS SDK obeys the project's server switches: it skips the crash handler unless `autocapture_exceptions_opt_in` is on.

## Environment variables

Set them with `npx convex env set` and never commit values. Most are the `process.env` reads in `convex/`. The APNs keys (`APNS_*`) are read through `readApnsConfig(process.env)` in `lib/apns.ts`, so a grep for `process.env.APNS` misses them. Non-obvious ones:

- `CLERK_DEV_JWT_ISSUER_DOMAIN` and `CLERK_DEV_SECRET_KEY` are stored on `api.paeonia.no` only for `scripts/local-backend`, `scripts/test-couple` and `scripts/sim-sign-in`. The deployment itself ignores them.
- While `CLOUDFLARE_TURN_KEY_ID` and `CLOUDFLARE_TURN_API_TOKEN` are unset, `calls:get_call_ice_servers` returns no ICE servers. A local backend leaves them unset.
- `POSTHOG_PERSONAL_API_KEY` has only `person:write` and `query:read`. While it is unset, PostHog deletes wait in `admin:operator_inbox` and account deletion still finishes.
- `WEATHERKIT_KEY_ID`, `WEATHERKIT_TEAM_ID`, `WEATHERKIT_SERVICE_ID` and `WEATHERKIT_PRIVATE_KEY` are a WeatherKit key from the Apple Developer account (Certificates, Identifiers & Profiles, a key with WeatherKit enabled) and its service identifier, read by `readWeatherKitConfig` in `lib/weatherKit.ts`. While any is unset, nobody's weather is looked up, and a local backend leaves them unset.
- `PAEONIA_DATA_EPOCH` is optional. Change it only after a restore or a hand edit of game rows.

## Breach notice

When a breach puts people at high risk, GDPR Art. 34 asks that they are told without undue delay. `docs/legal/breach-routine.md` is the routine. Run both commands against `api.paeonia.no`. The functions' comments in `admin.ts` give the limits.

```sh
npx convex run admin:operator_send_breach_notice '{"p_notice_id":"2026-11-18-backup","p_title":"About your Paeonia data","p_body":"...","p_title_nb":"Om Paeonia-dataene dine","p_body_nb":"..."}'
npx convex run admin:operator_list_account_emails
```

The push opens the app, which has no screen for the notice, so say in the body where to read more. Send the email by hand from `contact@paeonia.no` with the addresses in Bcc. It also reaches people who turned notifications off, were banned or deleted the app.
