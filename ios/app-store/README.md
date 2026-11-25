# App Store Connect

Paeonia uses the same ASC CLI workflow as Tidex. Metadata and screenshot commands print a read-only plan by default. Add `--apply` only when an upload is authorized. The helpers never upload a binary, submit for review or release the app.

## Setup

`config.json` pins the CLI version (`cliVersion`) and holds the copyright. On another machine, install that binary from the [ASC releases](https://github.com/rorkai/App-Store-Connect-CLI/releases) and verify its checksums. `ASC_BIN` can point outside `PATH`. Check a CLI upgrade against the commands below before changing `cliVersion`.

The ignored `ios/app-store/.env` is a symlink to `~/Documents/Privat/Utviklernøkler/Secrets/Paeonia/asc.env`, with `ASC_KEY_ID`, `ASC_ISSUER_ID` and `ASC_PRIVATE_KEY_PATH`. Recreate it in a fresh checkout, or set the three variables, which override the file.

## Metadata

From the repository root:

```sh
bun run --cwd ios generate-metadata:source-only
bun run app-store:validate
bun run app-store metadata            # plan
bun run app-store metadata --apply
```

`ios/Scripts/appstore-metadata-source.json` is the source for English, British English keywords and Norwegian. A new version inherits the latest earlier version's translated fields and URLs, and generation keeps fields it does not manage.

Ordinary uploads leave review information alone. `bun run app-store review-metadata` manages only promotional text and the review `notes` in `metadata/review-information.json`, and refuses the unresolved `{{REVIEW_CODES}}` marker. Refresh the codes with `bun run review-codes:mint` and copy its notes into that file first.

## Screenshots

The sets live in `ios/ASConnectScreenshots/<version>/3d/<locale>/`, which git ignores, as six iPhone and six iPad images per locale.

```sh
bun run app-store screenshots                                  # plan
bun run app-store screenshots --device ipad --replace --apply
```

Uploads skip matching images. `--replace` replaces only the selected device families and languages. Uploads across sets are not atomic, so keep partial receipts after a failure and inspect them before retrying.

## App previews

The films are `ios/ASConnectScreenshots/<version>/app-preview/<locale>/paeonia-showcase-<locale>.mp4`, one for `en-US` and one for `no`, on the Mac that rendered them. [video/README.md](../../video/README.md) says how to render them again.

`bun run app-store` does not upload previews. Use `asc` through `withAsc` in `scripts/lib/app-store-connect.mjs`: `asc video-previews upload --version-localization <id> --path <film> --device-type IPHONE_67 --time-code 00:00:05:00 --replace --confirm` per language, with `--dry-run` first. The localization ids are in the `screenshots` plan output. The poster frame at 5.0 s holds the question under its headline. The frame at 2.0 s is also clean.

## Creative assets

`bun run app-store:creative-assets` renders the iOS 27 Product Page Header and Search Results artwork into `ios/ASConnectScreenshots/<version>/creative-assets/`, with a placement preview sheet.

## Direct CLI

`bun run asc <command>` uses the pinned CLI and the same credentials, and permits writes. For read-only diagnostics put the global flag first: `bun run asc --read-only apps list --bundle-id no.paeonia.app`.

Verify changes to the helpers with `node --test scripts/test-app-store.mjs` and `bun run app-store:validate`.
