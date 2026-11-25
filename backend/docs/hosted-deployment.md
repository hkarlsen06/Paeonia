# Hosted deployment, local backend, environment variables, and breach notice

Read this guide before deploying, editing hosted data, changing environment variables, running a local worktree backend, or sending a breach notice.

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

The hosted Convex is self-hosted on the `one-s` server (`ssh one-s`). The stack lives in `/srv/paeonia/convex` and runs with docker compose: the Convex backend and the dashboard. Documents are SQLite in `./data`. Stored files, deployed modules, search indexes and snapshot exports and imports are in five Cloudflare R2 buckets in the EU jurisdiction, named `paeonia-convex-files`, `-modules`, `-search`, `-exports` and `-snapshot-imports`. The R2 key is in `.env` next to the compose file and can reach only those buckets. The compose file sets `STORAGE_MAX_INTERMEDIATE_PART_SIZE=5242880`. Keep it. R2 rejects a multipart upload whose parts before the last differ in size, and Convex otherwise doubles the part size from 5 MiB, so every file write or export over about 15 MiB fails with `InvalidPart`. The backend's `mem_limit` is 2560m. At 768m a burst of requests after pairing filled the cap, every request stalled for about 15 seconds while the kernel reclaimed memory, and the kernel then killed the backend. If requests stall or the backend restarts on its own, check `journalctl -k | grep oom-kill` and the container's `memory.events` before raising `APPLICATION_MAX_CONCURRENT_QUERIES`. The backend also has `mem_reservation: 1536m`, which sets `memory.low` on its cgroup, so the kernel reclaims other processes' memory before the backend's. On 2026-11-25 diagnostic containers from another job squeezed the host. The kernel swapped part of the backend out and cut its file cache from 631 MiB to 10 MiB, and every function in the next login burst timed out after 1 second. Give one-off containers on this host their own `--memory` limit. Both containers bind to localhost, and Caddy terminates TLS. Both log to journald (`logging: driver: journald` in the compose file), which deletes logs after 30 days (`/etc/systemd/journald.conf.d/retention.conf`), as the privacy policy says. `sudo -n docker logs` still reads them. Caddy writes no access log.

Hosted runtime upgrades and rollback use the shared tools in `/srv/convex-runtime/source` on one-s, which Tidex shares. Its `README.md` gives the steps. The Tidex repo that tracked them is archived off the Mac, so edit the server copy and keep the previous copy as `source.<revision>`. To move to a newer Convex release, point `release.json` at the release's assets, at the startup scripts of its revision and at the official base image tagged with that revision. The hosted backend and dashboard use the pinned November 17, 2026 Convex release (`precompiled-2026-11-17-316a9b4`) with packaged jemalloc. Keep the image manifest, build source and allocator settings in recovery backups. Physical rollback must restore SQLite and its R2 objects together.

Paeonia stays self-hosted. Do not propose moving to hosted Convex unless the developer raises it or running the server clearly costs more than about 5% of revenue. Hosted Convex in the EU has no included usage and bills every call, so its cost grows with users, while the server costs a fixed $9 a month. When traffic needs more, first make reads fewer and cheaper, then move from SQLite to Postgres or MySQL in its own container. SQLite has one connection behind one lock, so raising `APPLICATION_MAX_CONCURRENT_QUERIES` does not help. The privacy policy (the marketing legal dictionaries) says the database runs in Leipzig, so any move must update it. The policy and the export README (`lib/dataExportReadme.ts`) also say that the backup is stored with Cloudflare in the EU and that Clerk, Cloudflare and PostHog are the American providers, so a new backup location or provider must update both.

`/srv/backup/paeonia-backup.sh` backs up the deployment, with its settings in `/srv/backup/paeonia.conf`. A systemd timer runs it every night at 03:25 UTC. It takes a snapshot export without files, plus a config archive with the stack's `.env`, `admin-key`, compose file, the output of `convex env list`, and the shared runtime source and image manifests. Both go to `/srv/paeonia/backups` (14 kept) and offsite to R2, where copies older than 3 days are deleted (`OFFSITE_KEEP_DAYS`). Stored files are kept once instead of in every export. `/srv/backup/paeonia-files.py add` writes the list of stored files into the export as `_storage/documents.jsonl`, from the internal query `backup:list_stored_files`, because the CLI cannot read the `_storage` system table on this deployment. The query lists only files that a media asset or a report snapshot copy holds (`blobHoldsContent` in `lib/mediaOrphans.ts`), and a profile photo only while a profile shows it, so a page can hold fewer files than asked for, and the script pages until `isDone`. It leaves out "Download my data" zips. Each one repackages files the backup already holds under a new sha256, so a few from someone with many videos would add gigabytes a night. A restore loses at most a download that was waiting, and the person asks for a new one. It then downloads each file whose sha256 it has not seen into `/srv/paeonia/backups/files/`, named by that hash. The files go once to `r2crypt:paeonia-files/`. A file is deleted from the server when no kept export lists it, and from R2 when no export in R2 lists it, so deleted content leaves the backups within 14 days, as the privacy policy says. The run then calls `/srv/backup/prune-upgrade-copies.sh`, which deletes Paeonia's runtime upgrade checkpoints, rehearsal copies and `r2crypt:convex-upgrades/paeonia/` exports after `UPGRADE_KEEP_DAYS` (14, in `paeonia.conf`), because each holds the whole database. The export gets its `export-<stamp>.zip` name only after its files are in, so the watchdog's age check also catches a failed file step. On 2026-11-18 the nightly export was 2.5 MB and the files 74 MB (294 files, 291 after deduplication). The first run took 56 s, and a night with nothing new took 12 s.

R2's free 10 GB counts every bucket in the account. On 2026-11-18, once the copies from before encryption expire, the account holds about 2.4 GB: Tidex backups and the runtime upgrade copies in `tidex-supabase-backups` (about 1.9 GB), `paeonia-convex-modules` (217 MB, which grows with every deploy) and `paeonia-convex-files` (689 objects and 139 MB, while `_storage` lists 294 files and 74 MB). The difference is files the app deleted. Self-hosted Convex's `ctx.storage.delete` removes the `_storage` row and never the R2 object, whatever `DOCUMENT_RETENTION_DELAY` is: in the backend source (release `precompiled-2026-11-17-316a9b4`) only the exports bucket and old source packages ever get an object deleted. On 2026-11-21 the bucket held 788 objects (150 MB), of which 382 belonged to live `_storage` rows and 406 (66 MB) to deleted files, the oldest from 2026-10-14. An object's key is the `storageKey` of its `_storage` row, which only the SQLite file shows, not the functions or the CLI. So `/srv/backup/prune-r2-orphans.py --apply`, which the nightly backup runs last, deletes objects in `paeonia-convex-files` and `paeonia-convex-search` that no document revision in the SQLite file names and that are older than a day. Convex keeps old revisions about 2 days, so a deleted file leaves R2 about 3 days later. The cleanup scans a private SQLite snapshot. It copies the live database in short steps because a long read in rollback journal mode can block a Convex commit and restart the backend. If the snapshot fails or a live storage key is missing from R2, the cleanup aborts and emails the operator after the offsite backup has already been written. The first run on 2026-11-21 deleted 400 files (64 MB) and 726 old search index pieces, which hold the text of deleted messages. Each GB of stored files costs about 2 GB of R2, the live copy and the backup copy, so the account crosses 10 GB at about 3.8 GB of stored files. That is about 45 videos at the 80 MiB limit. The test data grew by 9 MB in the two weeks before. Another timer runs it hourly with `db-only`, which writes an export without files and keeps it on the server only (48 kept). Self-hosted Convex does not delete old export and import zips from its R2 buckets, so `paeonia-convex-exports` and `paeonia-convex-snapshot-imports` have a lifecycle rule that deletes objects after 1 day. The script uses the Convex CLI pinned in `/srv/paeonia/cli`. When `backend/package.json` moves to a new major version, update that copy too.

The offsite copies are encrypted before they leave the server, because the config archive holds the stack's `.env` and admin key. `/srv/backup/offsite.sh`, which the Paeonia, Tidex Supabase and Tidex Convex backup scripts share, copies through the rclone crypt remote `r2crypt` into `r2:tidex-supabase-backups/crypt/`, so Cloudflare stores encrypted file names and contents. The remote and its keys (a password and a salt) are in `/srv/backup/one-s-backup-crypt.env` on `one-s`, readable by root only. A second copy is on the Mac at `~/Documents/Privat/Utviklernøkler/Secrets/one-s-backup-crypt.env`. Nobody can read the offsite copies without that file, so keep both copies, and never commit or print it. Copies made before 2026-11-18 are plain files under `r2:tidex-supabase-backups/paeonia/`, and the same script deletes them as they pass 3 days. `/srv/backup/README.md` on the server covers all three backups and the Tidex restores.

`/srv/backup/watchdog.sh` runs every 5 minutes for both Tidex and Paeonia. To identify the failing check, read the lines after `PROBLEMS:` in `sudo journalctl -u supabase-watchdog.service`. The service exits with status 1 for any reported problem, including capacity warnings. It emails an alert when `api.paeonia.no/version` fails, when `convex-backend-1` is unhealthy, when the newest backup is too old, or when a report, a correction request, a stuck account deletion or a PostHog delete that ran out of tries waits for the operator (it runs `admin:operator_inbox`). A failed nightly backup also emails at once (`OnFailure=backup-failed@%N.service` on `paeonia-backup.service`).

The Paeonia capacity alert fires when memory outside disk file cache stays at or above 70% of `mem_limit` for at least 10 minutes. Shared memory and tmpfs count toward that limit. The watchdog also alerts when Linux records at least one task stalled on memory for 1% of the time between checks, when an out-of-memory event occurs, or when Convex turns away or times out requests. A function that runs past its time limit (`Function execution timed out`) shows up only in the function log, the stream behind `npx convex logs`, and never in `docker logs`. So the watchdog also reads `/api/stream_function_logs` with the admin key and alerts when a function timed out in the last 6 minutes. The alert names the functions. The backend keeps only the latest function log entries in memory, so the compose file raises `MAX_UDF_EXECUTION` from 1000 to 10000. A login burst then does not push a timeout out of the log before the next check. The journal records memory-limit hits, file cache, anonymous memory, swap, and stall time. Compare those counters before raising `mem_limit`.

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

To restore, stop the stack, move `./data` aside and start the stack again, so the backend starts empty with the same instance secret and admin key. Then run `convex env set --force --from-file convex.env` with the file from the config archive, deploy `main` with `scripts/deploy-backend`, and run `convex import --replace-all -y <full.zip>`. Then run `convex env set PAEONIA_DATA_EPOCH "$(uuidgen)"`. Phones keep their own copy of a game when the server's copy has a lower version, so without a new epoch they hold on to games the restore rolled back. Last, delete the accounts that were deleted after the backup was taken, whose Clerk users are gone while the restore brought their rows back. `convex run accountDeletion:reconcile_deleted_clerk_users` lists them, and `convex run accountDeletion:reconcile_deleted_clerk_users '{"apply":true}'` starts the normal account deletion for each. It reads Clerk with the deployment's `CLERK_SECRET_KEY`, and it refuses when more than half of the accounts have no Clerk user, which means that key belongs to another Clerk instance. Run the CLI from `/srv/paeonia/cli` on the server, with `CONVEX_SELF_HOSTED_URL=http://127.0.0.1:3210` and the admin key. Switching between local and S3 storage follows the same steps.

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

Hosted origins:

- `https://api.paeonia.no` is the Convex client API origin. Use it for all hosted client configuration.
- `https://actions.paeonia.no` is the Convex HTTP actions origin. It serves signed media URLs (`GET /media`) and Apple App Store server notifications (`POST /apple/server-notifications`).
- `https://convex.paeonia.no` is the Convex dashboard. It is reachable on the tailnet only.
- `wss://relay.paeonia.no/canvas` is the live drawing relay (`relay/`), a Cloudflare Worker with one Durable Object per couple.
- `https://relay.paeonia.no/map` is the map proxy, a route on the same Worker. The Us tab's map loads from OpenFreeMap through it.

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

## Environment variables

Set them with `npx convex env set`. The names are the `process.env` reads in `convex/`. Never commit values. Non-obvious ones:

- `CLERK_DEV_JWT_ISSUER_DOMAIN` and `CLERK_DEV_SECRET_KEY` are the development Clerk instance. `api.paeonia.no` does not use them. It stores them for `scripts/local-backend`, `scripts/test-couple` and `scripts/sim-sign-in`.
- `APPLE_SIGN_IN_*` is the Sign in with Apple key that account deletion uses to revoke Apple tokens. `INVITE_CODE_PEPPER` hashes invite codes.
- `CLOUDFLARE_TURN_KEY_ID` and `CLOUDFLARE_TURN_API_TOKEN` are the Cloudflare Realtime TURN key. While they are unset, `calls:get_call_ice_servers` returns no ICE servers, and a local backend leaves them unset.
- `POSTHOG_PERSONAL_API_KEY` has only the `person:write` and `query:read` scopes on project 309819. Account deletion and turning off usage statistics use it to delete the person's data. While it is unset, those deletes retry and then wait in `admin:operator_inbox`, and the account deletion itself still finishes. The monthly `delete-inactive-analytics-persons` cron uses it to find people inactive for a year.
- `PAEONIA_ADMIN_CLERK_USER_IDS` is the comma-separated Clerk user ids of the admins.
- `PAEONIA_DATA_EPOCH` is optional and reads as an empty string while unset. Change it only after a restore or a hand edit of game rows (see Hosted deployment).

## Breach notice

When a personal data breach puts people at high risk, GDPR Art. 34 asks that they are told without undue delay. Two operator commands reach them. Run both against `api.paeonia.no` (see Hosted deployment).

```sh
npx convex run admin:operator_send_breach_notice '{"p_notice_id":"2026-11-18-backup","p_title":"About your Paeonia data","p_body":"...","p_title_nb":"Om Paeonia-dataene dine","p_body_nb":"..."}'
npx convex run admin:operator_list_account_emails
```

- `operator_send_breach_notice` queues one push per phone of every account through `notification_outbox`, 50 accounts per mutation, a second apart. It ignores the notification settings, and a phone whose language is Norwegian gets the `_nb` text when both are given. The title holds at most 200 characters and the body 1000. `p_notice_id` is a name you pick. A phone gets each notice once, so run the same command again after an error. The push has the kind `breach_notice` and opens the app. Say in the body where to read more, because the app has no screen for the notice.
- `operator_list_account_emails` asks Clerk for the email address of every account and stores nothing. Send the notice by hand from `contact@paeonia.no` with the addresses in Bcc. `without_email` counts accounts with no address at Clerk. An email also reaches people who turned notifications off, were banned, or deleted the app.

