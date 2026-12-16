# Alex, the automated review partner

Use only for a later encrypted candidate. Leave the held build, its accounts and the hosted deployment alone. Each partner is a real encrypted client with its own keys. It can read what the reviewer shares with it. Use fictional content only.

## Rehearse on disposable data

From the repository root, run `scripts/ensure-deps backend`, `scripts/review-partner/build`, `scripts/review-partner/serve --test`, then `scripts/review-partner/rehearse` and `scripts/review-partner/rehearse --purchase`. Each rehearsal uses the existing Clerk development fixtures against a fresh local Convex instance. The purchase rehearsal checks that a returning buyer on a new device still has expired access before pairing. It also checks the paired paywall as a separate regression case. Both checks use temporary grants. Verify StoreKit on the [signed candidate](../../docs/release/app-review-recording.md).

The build checks the hashes of [Potion Base 8M](https://huggingface.co/minishlab/potion-base-8M) and its vocabulary. Inference runs inside Alex. Only the latest text in Just us selects a reply. Game hints use the actual board. Leaving the relationship, changing the pair or losing access ends the session. Closing the app does not. Active play lasts up to 24 hours after pairing.

## Stage the Linux image

Use a private, empty build directory on depressed-louis. Keep account state out of it. Run from the checkout on the build machine.

```sh
scripts/review-partner/build --linux | ssh depressed-louis 'set -eu
  umask 077
  dir=$(mktemp -d)
  cd "$dir"
  tar xf -
  ./image
  cd ..
  rm -rf "$dir"'
```

The image test runs offline. Building the image starts no service. Use a separate container and private persistent directory for **each** invitation. On the host, set `STATE` to that directory's absolute path and `NAME` to a unique short label such as `rehearsal1`. Use UID and GID 10001, mode 0700 for the directory and 0600 for each input file. Keep the directory off shared storage and out of backups.

```sh
review_partner() {
  local command=$1
  shift
  sudo -n docker "$command" --name "paeonia-review-$NAME" --read-only --cap-drop=ALL --security-opt=no-new-privileges \
    --memory=512m --cpus=1 --tmpfs /tmp:mode=1777 --mount "type=bind,src=$STATE,dst=/state" \
    "$@"
}
```

## Activate only for an authorized review

Install [the service template](paeonia-review@.service) in `/etc/systemd/system/` on depressed-louis and run `sudo -n systemctl daemon-reload`. It starts the same container on boot and limits restarts on errors. The image build never installs it.

Use one isolated inbox for two distinct sign-in addresses. Verify that Clerk treats them as separate users and that both sets of codes arrive in that inbox. Alex needs a separate address the reviewer cannot access.

1. Create a fresh Clerk account for Alex on a trusted machine. Use one verified synthetic email, no linked identities and server-managed `public_metadata.paeonia_review_partner` set to Boolean `true`. Check the session lifetime.
2. Create the reviewer account with the inbox's primary address. Call `identity:launch` with `p_private_client: true` as the reviewer and write only `profile.user_id` to `reviewer`. Call `identity:complete_profile_onboarding` with only `p_time_zone_id` set to `Europe/Oslo`. Check that the profile has a completion date, time zone and time zone update date. Leave the name and photo blank and revoke the provisioning session. Only the reviewer's phone sets up encryption.
3. Request a 300-second Clerk sign-in token for Alex via `POST /v1/sign_in_tokens`. Stream only the ticket through SSH into `ticket`. Keep admin keys off the host and tickets out of arguments, environment variables and logs.
4. Run `review_partner run --rm paeonia-review-partner prepare`. After `owner-ready`, issue a `review` grant for at least 31 days to the Paeonia UUID in `owner`. Run `entitlementGrants:create_entitlement_grant` from the trusted machine.
5. Run `review_partner create paeonia-review-partner serve`, then `sudo -n systemctl enable --now "paeonia-review@$NAME.service"`. Wait for `invitation-ready` in the journal. Send one message titled "Invite from Alex" to the primary address. Its entire body should be the full private link in `invitation`, with no signature, tracking or wrapping. Keep it out of the notes. It expires after 30 days or one use.

The [review command](../../docs/release/app-review-recording.md#upload-and-submit) pipes the expected reviewer’s Paeonia UUID on one line into `sudo -n docker exec -i "paeonia-review-$NAME" /app/serve ready` on the host. Allow 20 seconds for a new poll. Only a zero exit with `invitation-ready` confirms Alex still has the keys, an active review grant and a pending invitation for that reviewer. The check changes no pairing or account data.

## Purchase account

Use the second address on a separate test phone with a dedicated Apple sandbox tester. Complete setup with fictional details, buy monthly in the sandbox, stop renewal and let the subscription expire. Sign out. Verify the sandbox transaction and check that `user_entitlement` has source `storekit`, status `expired` and no access.

Keep this buyer unpaired. Never share the invitation Paeonia generates after purchase. The reviewer uses Sign in to reach the paywall. The buyer needs no Alex instance, grant or incoming invitation.

## During review

Monitor the container and Clerk session through review. Investigate a hard failure before retrying. For renewal, stop that unit, deliver a new ticket for the same subject and run `sudo -n docker run --rm --read-only --cap-drop=ALL --tmpfs /tmp --mount "type=bind,src=$STATE,dst=/state" paeonia-review-partner renew`. Start the unit again. Revoke superseded sessions.

After `partner-ended`, the paired account keeps its normal access and Alex stops responding. When review ends, disable and stop the unit, remove the container, revoke the sessions and grant, retire the synthetic identities and securely remove the private volume including its encryption keys.
