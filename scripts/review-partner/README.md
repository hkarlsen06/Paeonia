# Alex, the automated review partner

Rehearse on a local backend and reach the hosted one only for an authorized review. Each partner is a real encrypted client with its own keys. It can read what the reviewer shares with it. Use fictional content only.

## Rehearse on disposable data

From the repository root, run `scripts/ensure-deps backend`, `scripts/review-partner/build`, `scripts/review-partner/serve --test`, then `scripts/review-partner/rehearse` and `scripts/review-partner/rehearse --purchase`. Each rehearsal uses the existing Clerk development fixtures against a fresh local Convex instance. The purchase rehearsal checks that a returning buyer on a new device still has expired access before pairing. It also checks the paired paywall as a separate regression case. Both checks use temporary grants. Verify StoreKit on a TestFlight build.

The build checks the hashes of [Potion Base 8M](https://huggingface.co/minishlab/potion-base-8M) and its vocabulary. Inference runs inside Alex. Only the latest text in Just us selects a reply. Game hints use the actual board. Leaving the relationship, changing the pair or losing access ends the session. Closing the app does not. Active play lasts up to 24 hours after pairing.

## Prepare a review

`scripts/review-partner/setup` shows what exists. `scripts/review-partner/setup --apply` deletes the previous set and makes a new one: the reviewer, the purchase account and Alex on down-south, with his invitation in the [inbox](../review-inbox/README.md) and the logins in `~/.local/share/paeonia-release/review/access.json`. When the sources changed, it builds the Linux image on this Mac in its own Colima VM and copies it over, so the server never compiles anything. [The script's header](setup) lists the options. It writes to production, so run it only with the developer's go-ahead.

- Each reviewer needs a new set. An invitation works once, and nobody can open another phone's history.
- The invitation expires after 30 days. Alex's sign-in lasts longer.
- The purchase account had a monthly review grant that has run out, so it opens on the subscription screen. Apple asks for an account with an expired subscription.
- A rehearsal uses its own set through `--name`, so it never takes Apple's invitation.
- down-south has [the service template](paeonia-review@.service) in `/etc/systemd/system/`. It starts Alex on boot and limits restarts on errors.
- Alex shares down-south with the production backends and the backend's admin key. Keep him non-root, read-only, capped and limited to his own folder, and never give him a key.

`bun run app-store review` asks the running container for `invitation-ready` before it uploads or submits. Only that answer confirms Alex still has the keys, an active review grant and a pending invitation for that reviewer. The check changes no pairing or account data.

## During review

Read Alex's log with `ssh down-south sudo -n docker logs paeonia-review-appreview`. Investigate a hard failure before you replace the set. After `partner-ended`, the paired account keeps its normal access and Alex stops responding. When the review ends, `setup --end --apply` removes the container, its keys and all three accounts.
