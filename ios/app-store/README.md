# App Store Connect

Metadata and screenshot commands print a read-only plan by default. Add `--apply` only when an upload is authorized. Only the review command with both `--apply` and `--submit` submits for review. It requires manual release.

## Setup

Install the CLI version that `config.json` pins (`cliVersion`) from the [ASC releases](https://github.com/rorkai/App-Store-Connect-CLI/releases) and verify its checksums. `ASC_BIN` can point outside `PATH`. Check a CLI upgrade against the commands below before changing `cliVersion`.

The ignored `ios/app-store/.env` is a symlink to `~/Documents/Privat/Utviklernøkler/Secrets/Paeonia/asc.env`, with `ASC_KEY_ID`, `ASC_ISSUER_ID` and `ASC_PRIVATE_KEY_PATH`. Recreate it in a fresh checkout, or set the three variables, which override the file.

## Metadata

From the repository root:

```sh
bun run --cwd ios generate-metadata:source-only
bun run app-store:validate
bun run app-store metadata            # plan
bun run app-store metadata --apply
```

`ios/Scripts/appstore-metadata-source.json` is the source.

## App Review

Metadata uploads leave review information alone. [Ship an update](../../docs/release/checklist.md#ship-an-update) has the whole sequence. `review-notes.txt` is the template for the notes, and `review.json` holds what is new in each version and the [recording](../../docs/release/app-review-recording.md) it reuses. `bun run app-store review` prints the notes Apple will read and checks the attached build, the login, the recording and Alex. `--apply` uploads, and `--submit` needs the developer's word.

## Screenshots

The sets live in `ios/ASConnectScreenshots/<version>/3d/<locale>/`, which git ignores.

```sh
bun run app-store screenshots                                  # plan
bun run app-store screenshots --device ipad --replace --apply
```

Uploads across sets are not atomic, so keep partial receipts after a failure and inspect them before retrying.

## App previews

After [rendering the films](../../video/README.md), copy each full-quality `paeonia-showcase-<locale>.mp4` from `video/blender/out/` into `ios/ASConnectScreenshots/<version>/app-preview/<locale>/` for `en-US` and `no`. Git ignores these files.

`bun run app-store` does not upload previews. Use `asc` through `withAsc` in `scripts/lib/app-store-connect.mjs`: `asc video-previews upload --version-localization <id> --path <film> --device-type IPHONE_67 --time-code 00:00:05:00 --replace --confirm` per language, with `--dry-run` first. The localization ids are in the `screenshots` plan output. The poster frame at 5.0 s holds the question under its headline. The frame at 2.0 s is also clean.

## Creative assets

`bun run app-store:creative-assets` renders the iOS 27 Product Page Header and Search Results artwork into `ios/ASConnectScreenshots/<version>/creative-assets/`, with a placement preview sheet.

## Direct CLI

`bun run asc <command>` uses the pinned CLI and the same credentials, and permits writes. `bun run asc web …` uses the Apple web session from `asc web auth login` instead of the API key. The wrapper redirects common submission commands to the review workflow. For read-only diagnostics put the global flag first: `bun run asc --read-only apps list --bundle-id no.paeonia.app`.

Verify changes to the helpers with `node --test scripts/test-app-store.mjs scripts/test-app-review.mjs` and `bun run app-store:validate`.
