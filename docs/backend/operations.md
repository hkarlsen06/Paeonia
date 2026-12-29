# Backend operations

Read this before deploying, editing hosted data, touching `down-south`, changing environment variables or sending a breach notice. The scripts named here explain themselves in their headers.

## Local backend

While `scripts/local-backend` runs, plain `npx convex run`, `data` and `import` from `backend/` reach the local backend. Do not set `CONVEX_SELF_HOSTED_URL` in that shell, because the CLI then targets `api.paeonia.no`.

The default local fixture leaves the keys to the two devices. The backend refuses unsealed private content from every account, so a tool that writes readable rows, such as `scripts/app-store-content`, has no fixture to run on.

Live games still go through `relay.paeonia.no`, whose rooms are keyed by couple. Two worktrees that test live play with the same couple at the same time hear each other's strokes.

## Hosted deployment

`api.paeonia.no` is the only hosted deployment. It serves the App Store and TestFlight builds, and its accounts can belong to real people. Deploying `main` to it is pre-approved while every build in use keeps working, so keep the functions and payload shapes those builds call. `user_devices.app_version` lists them. Ask the developer before a deploy that breaks one. Report the deploy in your summary. Hosted rows change only through the app's own functions. An operator mutation, an import or any other hand edit on it needs the developer's go-ahead, and tests that write data run on `scripts/local-backend`.

Deploy with `scripts/deploy-backend`. When `backend/.env.local` exists, add `CONVEX_DEPLOYMENT=` (empty) to any other hosted command, because the CLI refuses it next to `CONVEX_SELF_HOSTED_URL`. A failed deploy regenerates `convex/_generated/api.d.ts`. Commit it before you retry, because the script refuses a dirty `backend/`.

Run operator functions with `npx convex run <module>:<function> '<json args>'` and the two hosted variables. Add `--identity '{"subject":"<clerk user id>"}'` to run a public function as a user.

**Hand-editing rows.** Export the table with `npx convex data <table> --format jsonLines`, and keep that file only until the edit is checked, because it holds people's data. Announce the import with `ssh down-south sudo -n /srv/backup/expect-snapshot paeonia <why>`, or the server emails a security alert. Load the edited file with `npx convex import --table <table> --replace -y <file>.jsonl`. `--replace` swaps the whole table, so the file must hold every row, and a write made after the export is lost. An internal mutation changes only the rows it names, so prefer one. `_system/frontend/patchDocumentsFields` fails on this deployment. After you delete or roll back game rows, set a new `PAEONIA_DATA_EPOCH`, or phones keep their newer copy of the old games. If finished Draw & Guess or Consensio rounds went and their game row stayed, also remove `round_totals` from that row, so the next read counts again.

**A new field.** Add it with `v.optional`, because rows written before the deploy lack it. To make it required, first deploy code that writes it on every insert, then fill the old rows with an internal mutation that works in pages to stay under Convex's per-mutation limits, and tighten the schema in a later deploy. Before you deploy an older schema without the field, remove its values, or the deploy fails.

### Encrypted accounts

The backend refuses private content from any account that has not enrolled, and from enrolled accounts when it is not sealed. No setting turns that off. Run checks on new synthetic accounts, never on a review account.

After a deploy that changes pairing, invitations or encryption, run [hosted-pairing](../../scripts/encryption-proof/hosted-pairing). With new synthetic accounts it deletes afterwards, it checks that an unenrolled account is refused, then drives a device-specific code through `typedInvites:register` and `typedInvites:exchange` and an expiring method choice through `partnerChecks:state` on a simulator. A client must never retry a private join as a public one. For enrollment, both approvals, a file round trip, revocation, recovery, export and deletion, follow the [verification plan](encryption-checks.md).

**Streak rest retirement.** The first encrypted deploy (`c9679ffa5`, 2026-12-16 at 11:05 UTC) recorded `retired_on` `2026-12-18` in the single `streak_rest_retirement` row. From that date in each couple's time zone, everyone needs an ordinary daily check-in. Never delete the row or move the date. A restore from a backup taken before 11:06 UTC on 2026-12-16 lacks the row, so insert this date again before the next streak scan, which would otherwise record a later one. If `failed_refresh_pass` stays set after a scan's last page, read the `streak_breaks failed` logs and repair the cause. Only a complete clean pass clears the marker. Run the internal function `streaks:retry_streak_rest_deadlines` with `{"failed_refresh_pass":1}`, substituting the current pass number. It returns `false` for a duplicate, stale or already running request.

**Storage sweep.** `media_sweep_progress.scan_from` advances after each sweep. `accountDeletion:requeue_after_restore` sets it back to 0, so the next sweep checks every file. If it stops, inspect the scheduled jobs. Never advance it by hand.

If a check fails, pause enrollment and new builds. Keep encrypted records behind compatible readers and authorization rules. Never go back to a server that accepts plaintext for enrolled accounts. Rehearse a [restore in isolation](#restore-safety) including files and a new game data epoch. Each phone can restore an exact chain of signed agreements it kept. A reset, multiple missing account changes or a rotation signed by a missing installation needs confirmation. A missing certificate can verify that old action without activating the missing phone. A fork, missing receipt, missing file or later write may require a newer backup. Never reset trust, request a user's key or discard a device to work around it.

### Handling deliberately shared evidence

Use only an assigned report. Review the note, selected text and target metadata in the retained case. Selected files have their own opening material in that case, separate from private media. In a protected workspace, pass the matching sealed blob and the complete snapshot row to `scripts/open-report-evidence SEALED_FILE NEW_PRIVATE_DIRECTORY < snapshot.json` on macOS. The [reader](../../scripts/open-report-evidence) validates the case, attachment, size and digest. Treat this as what the reporter supplied. Do not infer original authorship. Never put snapshot contents in process arguments, logs or tickets. Remove the local input, output and snapshot promptly after use. The first moderation action starts the evidence retention clock. If the reader refuses a file, check case identity and expiry. Do not request any approval or account key.

### The server

`down-south` is a KVM virtual server rented from Gigahost (the Value plan: 4 vCPUs, 8 GB RAM, 80 GB of NVMe that Gigahost mirrors) in its DC3 data centre in Sandefjord, Norway. Its firewall unit and backup key file still carry its old name, `one-s`. Gigahost runs the hardware, and the developer runs everything from the operating system up. Convex is self-hosted on `down-south` (`ssh down-south`) in `/srv/paeonia/convex`, as a docker compose stack of the backend, Postgres and the dashboard. Use `sudo -n docker ...` for stack operations. Read logs with `ssh down-south 'sudo -n docker logs --since 30m convex-backend-1'`. The admin key is in `/srv/paeonia/convex/admin-key`. Never commit or print it. Change the docker stack, Caddy or the server only when the task asks for it.

Settings that look odd and must stay:

- Documents are in Postgres 17 (`convex-postgres-1`, data in `/srv/paeonia/postgres`), in the database `paeonia`, which Convex names after `INSTANCE_NAME`. `POSTGRES_URL` names no database. Files, modules, search indexes and snapshots are in five R2 buckets in the EU (`paeonia-convex-files`, `-modules`, `-search`, `-exports`, `-snapshot-imports`). Paeonia moved from SQLite on 2026-11-25 with `/srv/convex-runtime/source/postgres-move.py`.
- `POSTGRES_MAX_CONNECTIONS=32` and Postgres `max_connections=64`. Convex opens up to 128 connections by default, and Postgres refuses more than 100. Convex caches prepared statements on each connection, so a pooler in transaction mode breaks it.
- One backend per database. A second backend on `paeonia`, such as a rehearsal pointed at it, takes the lease from the live one. `postgres-move.py rehearse-up` runs its own Postgres on an internal network.
- Postgres runs as uid 70 (`user: "70:70"`), which owns `/srv/paeonia/postgres`. The image's own uid 999 is a login account on this host. A new, empty data directory must be chowned to 70:70.
- `log_parameter_max_length=0`. Statements slower than a second are logged, and their parameters would put document contents in journald.
- `DOCUMENT_RETENTION_DELAY` and `SCHEDULED_JOB_RETENTION` only go up. Lowering retention and raising it again can wedge the retention worker for good (convex-backend issues #358 and #557).
- `STORAGE_MAX_INTERMEDIATE_PART_SIZE=5242880`. R2 rejects multipart uploads whose parts differ in size, and without it every file or export over about 15 MiB fails with `InvalidPart`.
- `HTTP_SERVER_TIMEOUT_SECONDS=900` (default 300). Convex cuts a request that takes longer, with a 408. On 2026-12-29 a 20 MB and a 60 MB upload on a slow line were cut after five minutes every time, so a long film could never arrive. All HTTP requests share 128 places, and a slow upload holds one until it is done, so don't raise this more than needed. Cloudflare takes at most 100 MB in one request.
- `mem_limit: 2560m`. At 768m a burst after pairing stalled every request for 15 seconds and the kernel killed the backend. If requests stall, check `journalctl -k | grep oom-kill` and the container's `memory.events` before raising `APPLICATION_MAX_CONCURRENT_QUERIES`. Postgres has its own `mem_limit: 1g`.
- `mem_reservation: 1536m` sets `memory.low`, so the kernel reclaims other processes' memory before the backend's. On 2026-11-25 diagnostic containers squeezed the host, the backend's file cache fell from 631 MiB to 10 MiB, and every function in the next login burst timed out. Give one-off containers on this host their own `--memory` limit.
- `MAX_UDF_EXECUTION=10000` (default 1000). The backend keeps only the latest function log entries in memory, and the watchdog's timeout check reads them.
- `SCHEDULED_JOB_RETENTION=3600` (default a week). Convex deletes finished scheduled jobs with a scan of every finished job. On 2026-11-25, still on SQLite, the rate limiter's background worker had left 270,000 jobs, and the scan stalled the backend for 3 s several times a minute.
- The containers log to journald, which deletes logs after 30 days, as the privacy policy says. Caddy writes no access log.

Runtime upgrades and rollback use `/srv/convex-runtime/source` on the server, shared with Tidex. Its `README.md` has the steps. Edit the server copy and keep the previous one as `source.<revision>`. The server copy stays canonical. Tidex's `~/repo/Tidex/backend/ops/convex-runtime/` mirrors it, except that its `runtime.md` is trimmed on purpose. Paeonia runs the stable `precompiled-2026-11-21-cf39368` with packaged jemalloc (since 2026-11-26); Tidex stays on its own pin. `upgrade.py` stops Postgres and copies its data directory into the checkpoint, and a physical rollback restores that copy and the R2 objects together. For the rehearsal, `prepare.py` dumps Paeonia's Postgres before it copies the buckets, and `rehearse.py` restores the dump into a Postgres of its own for each stage, so the new engine opens a copy of the live database in place and the rollback starts from the dump again. `prune-upgrade-copies.sh` deletes Paeonia's checkpoints and rehearsal copies after `UPGRADE_KEEP_DAYS=10`: a cold copy holds deleted revisions up to 2 days old, its bucket copies hold orphans up to about 3 days old, and the nightly prune can run a day late.

Paeonia stays self-hosted. Do not propose hosted Convex unless the developer raises it or the server costs more than about 5% of revenue. Hosted Convex in the EU bills every call, while the server is a fixed 124 kr a month with VAT. When traffic needs more, first make reads fewer and cheaper. The privacy policy (marketing legal dictionaries) and the export README (`lib/dataExportReadme.ts`) name the server's host and town (Gigahost, Sandefjord), the deletion of the old one.com database copy in Leipzig on 21 December 2026, the Cloudflare EU backup, and Clerk, Cloudflare and PostHog as the American providers. A move or a new provider updates both.

### Capacity

Down-south serves **20 active couples** (both partners with the app open at once) at good latency. Two runs on 2026-12-17 gave message delivery p95 of 0.64 s and 0.96 s at 20 couples (the second included the hourly backup), every write's p95 under 0.45 s except photo uploads (1 s with the file), and host CPU at 52-55% on average. At 25 couples delivery p95 passed 1 s in both runs and CPU peaked at 99-100%. At 35 CPU averaged 93%, and half the messages took over a second to arrive. Fewer than 1 in 1,000 calls failed: presence writes refused with 503 in the seconds new couples joined, and three dropped connections. Tidex was idle throughout.

- Each active couple costs about 0.09 of a core in the backend and 0.015 in Postgres. Postgres had at most 5 active connections, the disk was at most 5% busy on average, and relay frames took under 85 ms at p95.
- Backend memory, excluding file cache, reached 1.8-1.9 GB (70-75% of `mem_limit`) from 20 couples on in the second run, so the watchdog's 10-minute memory warning fired. There were no out-of-memory kills or limit hits. It comes down slowly after the load ends: half an hour after the first run it had fallen only from 1.78 to 1.26 GB.
- The first bottleneck is backend CPU spent rerunning live queries, about four fifths of execution time. The two daily snapshot queries take a quarter of it. In both runs every chat message or game move reran both on both phones, because it rewrote the couple's `streak_states` row with only a new `updated_at`. `patchStreak` in `lib/streaks.ts` now skips a write that changes nothing. No load test has run since, so the numbers above are from before it. The thread list, chat presence and badges come next, about a tenth each.
- When both partners send at the same moment, the sends conflict on the thread row and one is retried. With both phones sending back to back, a third of send attempts were retries, and on a saturated host 5% ran out of retries and failed with 503.

[`scripts/load-test/run`](../../scripts/load-test/run) measures this again. Its docstring has the command, and 30 couples take about 30 minutes.

### Backups

`/srv/backup/paeonia-backup.sh` runs nightly at 03:25 UTC and hourly with `db-only`. `/srv/backup/README.md` on the server covers the details and the restore. Decisions behind it:

- Exports carry no files. Files are kept once, by sha256, in `/srv/paeonia/backups/files/` and `r2crypt:paeonia-files/`, from the internal query `backup:list_stored_files`, because the CLI cannot read `_storage` here. "Download my data" zips are left out, since each repackages files the backup already holds.
- 14 nightlies stay on the server, 3 days offsite, 48 hourlies on the server only. Deleted content leaves the backups within 14 days, as the privacy policy says.
- Each nightly also writes `postgres-<stamp>.dump` (`pg_dump -Fc`) right after the export and keeps it on the server only. A failed dump lets the offsite copy and the cleanups run and fails the run at the end. It keeps what an export cannot, pending scheduled jobs and component state, but restores only into the same Convex runtime, and only while R2 still holds the files and search pieces it names. Keep two nights (`PG_DUMP_KEEP=2`). A dump can already refer to a file deleted since it was taken. Check the file inventory against separately retained copies before using it.
- Offsite copies are encrypted through the rclone crypt remote `r2crypt`, because the config archive holds `.env` and the admin key. The key file is `/srv/backup/one-s-backup-crypt.env` (root only) and `~/Documents/Privat/Utviklernøkler/Secrets/one-s-backup-crypt.env` on the Mac. Without it nobody can read the offsite copies. Never commit or print it.
- An interrupted upload can leave a file with no account or asset row. Every six hours the storage sweep checks unlinked files at least three hours old. It preserves files staged for import. After an outage, verify that `media_sweep_progress.scan_from` advances. Finalized screenshots from unsent problem reports join the deletion queue when the owner deletes their account.
- Self-hosted Convex removes the storage row on `ctx.storage.delete`. The next successful `/srv/backup/prune-r2-orphans.py --apply` removes the R2 object. It runs after hourly backups and during the nightly backup. It skips the hourly pass while the nightly file copy is active. Other objects, including search pieces, must be at least a day old and absent from all retained document revisions. A database or live storage mismatch stops deletion. The exports and snapshot-imports buckets have a separate one-day lifecycle rule.
- R2's free 10 GB covers every bucket in the account. Each GB of stored files costs about 2 GB of R2, so the account fills at about 3.8 GB of stored files, about 45 videos at the 80 MiB limit (measured 2026-11-21).
- The backup uses the CLI pinned in `/srv/paeonia/cli`. Update it when `backend/package.json` moves to a new Convex major.

### Restore safety

Keep the restored instance isolated from clients, external jobs, push delivery and outbound services. A perfectly intact older snapshot can reinstate an approved device, a former relationship, an old release grant or a deleted message. A phone's signed receipts protect its own trust history after contact. They cannot protect other people before contact or prove that all deletions survived.

1. For a planned restore, stop writes. Run `scripts/check-restore-inventory record SOURCE.zip TRUSTED.json` on the last authoritative portable export. Retain the manifest independently of the backup. A digest produced from the candidate itself proves nothing about freshness.
2. Run `scripts/check-restore-inventory check CANDIDATE.zip TRUSTED.json` **before** import. Use the same export options, including file storage. The [checker](../../scripts/check-restore-inventory) compares documents, components, the storage inventory and embedded files. Check separately stored files against their original hashes too. An assembled import may omit components, so compare the original source archives first.
3. If a trusted final inventory is unavailable, differs, or predates the last writes, keep traffic closed. Reconcile from independently retained later records or recover a newer source. A successful import, a matching old checksum or a new data epoch alone cannot establish safety.
4. Before reopening, verify the restored data independently, including access changes, account and content deletions, blocks, separated couples, file grants, pending releases and queues. Repeat the checks with synthetic clients. Keep external actions paused until their targets and permissions are current. A database dump needs the same checks against the last authoritative state. Never use production content for a test deployment.

The [local rehearsal](../../scripts/encryption-proof/restore) deliberately loads stale copies **only** into a disposable backend with synthetic data. It tests client repair independently of the decision to serve the database.

**Restore.** Stop the stack, move `/srv/paeonia/postgres` aside, create it empty (mode 700, owned by 70:70) and start the stack again, so Convex starts on an empty database with the same instance secret and admin key from `./data/credentials`. Then `convex env set --force --from-file convex.env` from the config archive, deploy `main` with `scripts/deploy-backend`, and `convex import --replace-all -y <full.zip>` (assemble it with `paeonia-files.py` from the config archive, which leaves out `_components/`: imported component state names scheduled jobs an export never carries, and a workpool whose batch worker says it is running never runs again). The import drops every queued job, so run `accountDeletion:requeue_after_restore` next. It queues the unfinished account deletions and PostHog deletes again. It then walks the rows for the [record cleanups](../../backend/convex/restore.ts) the import dropped: a deleted account's reactions, favorites, device keys and other rows, reactions in deleted chats, replaced history keys, and the code choices, typed invitations and one-off call plans that go at a set time. A person's device keys go only when their account deletion has completed. It also checks every file once, 32 a second, because deleted memories and chats, withdrawn private topics and opened view-once photos lose their files in jobs the import dropped. Files nothing shows are deleted within the next runs of `cleanup-media-storage`. The function log says `resume_record_cleanups finished` when the walk has queued the last cleanup, and `recheck_files_after_restore finished` when the file check is done. If either line never comes, run the function again. Running it twice is safe. A report keeps the file its reporter chose, so a restore needs nothing for report files. Set a new `PAEONIA_DATA_EPOCH`, or phones keep games the restore rolled back. Then run `accountDeletion:reconcile_deleted_clerk_users`, and again with `'{"apply":true}'`, to delete accounts deleted after the backup. On the server, run the CLI from `/srv/paeonia/cli` with `CONVEX_SELF_HOSTED_URL=http://127.0.0.1:3210`. The drill on 2026-11-18 restored the newest nightly into a throwaway local backend in about 3 minutes with every row and file matching.

**Restore a dump** (the newest two nights, same runtime): stop `backend` and `dashboard` and leave `postgres` up, then in `convex-postgres-1` run `dropdb -U convex paeonia`, `createdb -U convex paeonia` and `pg_restore -U convex -d paeonia --no-owner --exit-on-error` with the dump on stdin, and start the stack. The dump also holds the deployed code and env vars of its night, so deploy `main` and compare `convex env list` with the newest config archive. Set a new `PAEONIA_DATA_EPOCH` and run the deleted-account reconciliation as for an export. The drill on 2026-11-25 restored a nightly dump into a throwaway Postgres with every revision matching the live database up to the dump's time.

### Watchdog and security alerts

The network watchdog signs in every 45 seconds as a dedicated production Clerk user, `external_id` `network-watchdog-paeonia-v1`, which never opens the app, to check a signed-in query and subscription (described in the Tidex repo under backend/ops/CHECKS.md; recreate it with `signed_in_probe.py paeonia provision`). Leave it out of every Clerk cleanup, and delete only users marked `public_metadata.paeonia_hosted_check`, as `hosted-pairing` does.

`/srv/backup/watchdog.sh` runs every 5 minutes for Tidex and Paeonia and emails on: `api.paeonia.no/version` failing, an unhealthy backend or Postgres, a Postgres process killed or a crash restart in its log, a storage error in the backend log (`out_of_retention`, `Write failed. Unsure if transaction committed`, `Lease Lost`), an old backup, anything waiting in `admin:operator_inbox`, memory pressure, out-of-memory events, turned-away requests and function timeouts. A timeout (`Function execution timed out`) shows only in the function log behind `npx convex logs`, never in `docker logs`, so the watchdog reads `/api/stream_function_logs` with the admin key. A failed nightly emails at once. Read the lines after `PROBLEMS:` in `sudo journalctl -u backend-watchdog.service` to find the failing check.

It also runs `/srv/backup/security-watch.py` (`--dry-run` previews), which emails once per change. What matters for agents:

- A change to a watched file (`/srv/backup/security-watch.conf`: `authorized_keys`, sudoers, sshd config, the stacks' `.env` files, admin keys, the backup key, mail settings, rclone config, Caddy's token) sends an alert. Say so in your summary when a task changes one.
- A new listening port on a public or wildcard address sends an alert. Bind test servers to `127.0.0.1`.
- An unannounced snapshot export or import sends an alert. Before any `convex export` or `convex import` against `api.paeonia.no`, run `ssh down-south sudo -n /srv/backup/expect-snapshot paeonia <why>`, with a few plain words and no quotes or brackets. It covers 30 minutes.

Cloudflare Tunnel reaches public Caddy over HTTPS on loopback. Keep both `down-south-tunnel@4` and `down-south-tunnel@6` running. Restart one at a time and check its local readiness before touching the other. Only `caddy-private` waits for Tailscale. SSH, T3 and the dashboard stay on the tailnet. Reload firewall changes with `sudo systemctl reload one-s-guard` after checking them with `sudo nft -c -f /etc/one-s-guard.nft`. Stopping the unit leaves its rules in place.

### Hosted origins

- `https://api.paeonia.no`: Convex client API. Use it for all hosted client configuration.
- `https://actions.paeonia.no`: Convex HTTP actions, which serve `GET /media`, `GET /data-export` and `POST /apple/server-notifications`.
- `https://convex.paeonia.no`: the dashboard, tailnet only.
- `wss://relay.paeonia.no/canvas` and `https://relay.paeonia.no/map`: the drawing relay and the map proxy, one Cloudflare Worker (`relay/`).

The relay also decides whether the app opens, because it runs apart from down-south. `scripts/app-status` sets a minimum build and a maintenance screen in the Worker secret `APP_STATUS`, which a deploy leaves alone.

The script signs the status with the key in `~/Documents/Privat/Utviklernøkler/Secrets/Paeonia/app-status-signing-key.pem`, or in the file `PAEONIA_APP_STATUS_KEY` names. The key is on the operator's Mac only. Builds after 1.0.2 pin its public half (`SignedAppStatus`) and obey only a status it signed, so Cloudflare, and anyone who gets into the Cloudflare account, cannot write a status for them. They can keep a status from a phone, or serve an older signed one to a phone that has not obeyed a newer one. Builds up to 1.0.2 obey the unsigned copy in the same secret.

- Keep a backup of the key and of `app-status-last-signed.json` beside it. A build that pins a lost key can never be told to update or wait. Only builds that ship with a new key (`scripts/app-status new-key`) can.
- Keep a signed status to yourself until you publish it. It works on every phone that has not obeyed a newer one, whoever serves it, which is why `--dry-run` prints no signature.
- A maintenance screen lasts 24 hours unless `--hours` says otherwise, and builds after 1.0.2 open again when the hours are over. Run the command again to keep it up. Builds up to 1.0.2 show it until `maintenance off`.
- A setting starts from the status this Mac signed last (`app-status-last-signed.json`), and never from an older one the relay shows. When the live status is unsigned, as before the first signed one, the script stops and prints it. Add `--keep-unsigned` to sign it as printed, or run `clear` to drop it.
- The script stops when this Mac's clock and the relay's differ by more than five minutes, because a phone refuses a status older than the last it obeyed.
- A setting fails with a note to run `scripts/deploy-backend` when the deployed relay is too old to pass the signed status on.

### PostHog

Usage statistics are in EU project 309819, and `hog` on this Mac is logged in to it. Run HogQL with `hog query run "..."`. With `hog api call`, `project-settings-update` and `cdp-functions-partial-update` need `--confirm`, and project updates need `"id":"309819"`. The encrypted app disables automatic crash capture locally and clears queued reports from older builds before the SDK starts. With permission it still sends specific error codes and stack frames. Older builds can use the crash handler if `autocapture_exceptions_opt_in` is on.

## Environment variables

Set them with `npx convex env set` and never commit values. Most are the `process.env` reads in `convex/`, and `readApnsConfig` (`lib/apns.ts`) reads the `APNS_*` ones. Non-obvious ones:

- `POSTHOG_PERSONAL_API_KEY` has only `person:write` and `query:read`. While it is unset, PostHog deletes wait in `admin:operator_inbox` and account deletion still finishes.

## Breach notice

When a breach puts people at high risk, GDPR Art. 34 asks that they are told without undue delay. `docs/privacy/breach-routine.md` is the routine. Run both commands against `api.paeonia.no`. The functions' comments in `admin.ts` give the limits.

```sh
npx convex run admin:operator_send_breach_notice '{"p_notice_id":"2026-11-18-backup","p_title":"About your Paeonia data","p_body":"...","p_title_nb":"Om Paeonia-dataene dine","p_body_nb":"..."}'
npx convex run admin:operator_list_account_emails
```

The push opens the app, which has no screen for the notice, so say in the body where to read more. Send the email by hand from `contact@paeonia.no` with the addresses in Bcc. It also reaches people who turned notifications off, were banned or deleted the app.
