# Alex, the automated review partner

Use only for a later encrypted candidate. Leave the held build, its accounts and the hosted deployment alone. Each partner is a real encrypted client with its own keys. It can read what the reviewer shares with it. Use fictional content only.

## Rehearse on disposable data

From the repository root, run `scripts/ensure-deps backend`, `scripts/review-partner/build`, `scripts/review-partner/serve --test`, then `scripts/review-partner/rehearse` and `scripts/review-partner/rehearse --purchase`. Each rehearsal uses the existing Clerk development fixtures against a fresh local Convex instance. The purchase rehearsal uses a separate device directory for a returning buyer, replaces its key and checks that access is restricted. It has no Apple transaction. Verify StoreKit on the [signed candidate](../../docs/release/app-review-recording.md).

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

1. On a trusted operator machine, create a fresh Clerk partner with one verified synthetic email, no linked identities and server-managed `public_metadata.paeonia_review_partner` set to Boolean `true`. Check the session lifetime. Use a second fresh identity for the reviewer with a dedicated inbox they can open independently. Call `identity:launch` with `p_private_client: true` as the reviewer and write only the returned Paeonia `profile.user_id` to `reviewer`. For the primary pair, leave encryption and onboarding for the reviewer’s phone. Revoke the provisioning session.
2. For the purchase pair only, create an empty `purchase` file **before** preparing Alex. Sign in as the buyer on a separate test phone with a dedicated Apple sandbox tester. Complete setup with fictional details, buy monthly in the sandbox, stop renewal and let the subscription expire. Keep the buyer unpaired. Never share the invitation Paeonia generates after purchase. Sign out. Check the sandbox transaction and verify the buyer’s `user_entitlement` has source `storekit`, status `expired` and no access. Only this empty buyer account can use Start over during review.
3. From the trusted machine request a 300-second Clerk sign-in token for Alex via `POST /v1/sign_in_tokens`. Stream only the ticket through SSH into `ticket`. Never put an admin key on the host or pass a ticket in command arguments, environment variables or logs.
4. Run `review_partner run --rm paeonia-review-partner prepare`. After `owner-ready`, use the Paeonia UUID from `owner` on the operator machine to issue a `review` grant through `entitlementGrants:create_entitlement_grant`. For full access, allow at least 31 days. For purchases, use the monthly product UUID from [the catalog](../../backend/seed/subscription_products.json) as `p_product_id` and expire the grant in five minutes. Start the container before expiry. This creates no StoreKit transaction.
5. Run `review_partner create paeonia-review-partner serve`, then `sudo -n systemctl enable --now "paeonia-review@$NAME.service"`. Check the journal for `invitation-ready`. For the purchase pair, wait for the grant to expire and verify that neither account has access. Deliver the complete link in `invitation` only to the expected inbox. Never copy it to notes. An invitation expires after 30 days or one use. Prepare spare pairs for retries.
6. Monitor the container and Clerk session through review. Investigate a hard failure before retrying. For renewal, stop that unit, deliver a new ticket for the same subject and run `sudo -n docker run --rm --read-only --cap-drop=ALL --tmpfs /tmp --mount "type=bind,src=$STATE,dst=/state" paeonia-review-partner renew`. Start the unit again. Revoke superseded sessions.

After `partner-ended`, the paired account keeps its normal access and Alex stops responding. When review ends, disable and stop the unit, remove the container, revoke the sessions and grant, retire the synthetic identities and securely remove the private volume including its encryption keys.
