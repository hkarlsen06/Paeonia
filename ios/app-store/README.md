# App Store Connect

Paeonia uses the same ASC CLI workflow as Tidex. Metadata and screenshot commands show a read-only plan by default. Add `--apply` when an upload is authorized.

## Setup

`config.json` pins the CLI version. On another machine, install that binary from the [ASC releases](https://github.com/rorkai/App-Store-Connect-CLI/releases) and verify its release checksums. `ASC_BIN` can select an executable outside `PATH`. Check a CLI upgrade against the commands below before changing `cliVersion`.

The ignored `ios/app-store/.env` symlink points to `/Users/hkarlsen06/Documents/Privat/Utviklernøkler/Secrets/Paeonia/asc.env`. It contains `ASC_KEY_ID`, `ASC_ISSUER_ID` and `ASC_PRIVATE_KEY_PATH`. Environment variables override the file. The wrapper gives ASC a temporary key copy with mode 0600 and removes it afterward. Keep credentials outside Git. Recreate this symlink in a fresh checkout, or supply the three environment variables.

## Metadata

Run from the repository root:

```sh
bun run --cwd ios generate-metadata:source-only
bun run app-store:validate
bun run app-store metadata
bun run app-store metadata --apply
```

`ios/Scripts/appstore-metadata-source.json` remains the source for English, British English keywords and Norwegian. The generator writes `metadata/app-info/<locale>.json` and `metadata/version/<version>/<locale>.json`. The version comes from `ios/Version.xcconfig`. A new version inherits the latest earlier version's translated fields and URLs. Generation preserves fields it does not manage, including support, marketing and privacy URLs.

Ordinary metadata uploads leave review information unchanged. The separate `review-metadata` command reads `metadata/review-information.json` and manages only `notes`, so remote contact details and demo credentials stay unchanged. It rejects the unresolved `{{REVIEW_CODES}}` template marker before calling ASC. Refresh the reviewer codes with `bun run review-codes:mint` before a requested review upload, and copy its completed notes into this JSON file. The template in `ios/Scripts/app-review-notes.txt` explains the review journey.

Use `bun run app-store review-metadata` to plan only promotional text and review notes, and add `--apply` to upload them. Copyright lives in `config.json`.

## Screenshots

Capture and render the artwork with the existing screenshot scripts. Each locale has six iPhone and six iPad images in `ios/ASConnectScreenshots/<version>/3d/<locale>/`. The uploader stages only `iPhone-*.png` or `iPad-*.png`, checks opaque RGB PNGs and dimensions, and plans all selected sets before uploading any.

```sh
bun run app-store screenshots
bun run app-store screenshots --device iphone --locales en-US,no
bun run app-store screenshots --device ipad --replace --apply
```

Uploads skip existing matching images by default. `--replace` replaces only the selected device families and languages. Other sets stay unchanged. Uploads across several sets are not atomic. Keep partial receipts if a command fails and inspect them before retrying.

`--version 1.0.0` selects an explicit version. `--assets-dir <path>` selects an existing artwork directory. Neither option generates images or creates a remote version.

## App previews

The finished app preview films are in `ios/ASConnectScreenshots/<version>/app-preview/<locale>/paeonia-showcase-<locale>.mp4`, one for `en-US` and one for `no`. Git ignores that folder, like the screenshots, so the files exist only on the Mac that rendered them. [video/README.md](../../video/README.md) says how to render them again, and the screen recordings they need are in `ios/ASConnectScreenshots/<version>/raw/<locale>/`.

`bun run app-store` does not upload previews, but `asc` does. Run it through `withAsc` in `scripts/lib/app-store-connect.mjs`, which sets up the API key, with `asc video-previews upload --version-localization <id> --path <film> --device-type IPHONE_67 --time-code 00:00:05:00 --replace --confirm` for each language. Run it with `--dry-run` first. The version localization ids are in the `screenshots` plan output. It waits until Apple has processed the film. Each film is 886 x 1920 and 29.5 s, in H.264 with AAC sound, which App Store Connect accepts for every iPhone size. The poster frame is 5.0 s, where the question holds under its headline. The frame at 2.0 s is also a clean hold.

## Creative assets (Product Page Header & Search Results)

Render the iOS 27 App Store creative assets with:

```sh
bun run app-store:creative-assets
```

This writes opaque RGB PNGs (verified with `checkPNG`) into `ios/ASConnectScreenshots/<version>/creative-assets/` (or `--output <dir>`), along with a safe-area and iPhone placement preview sheet (`preview-app-store-mockups.png`):

- **Product Page Header (`21:9`, `3840 × 1646`, Art Safe Area `1646 × 661`):** `product-page-header-table.png` (recommended) and `product-page-header-islands.png` (alternate), language-agnostic 3D artwork rendered from `scripts/assets/app-store/creative/`.
- **Search Results (`3:2`, `3840 × 2560`, Art Safe Area `2168 × 1030`):** localized headline cards (`search-results-en-US.png`, `search-results-no.png`) and pure-visual 3-phone showcases (`search-results-showcase-en-US.png`, `search-results-showcase-no.png`), using the unmodified raw `1.0.0` captures and Three.js 3D iPhone models.

## Native commands and verification

`bun run asc <command>` uses the pinned CLI and the same credentials. This direct entry point permits writes. For read-only diagnostics, put the global flag first, as in `bun run asc --read-only apps list --bundle-id no.paeonia.app`.

The upload helpers never upload a binary, submit for review or release the app. They require an editable version when applying changes. Continue using the repository's Xcode wrappers for builds and tests.

```sh
node --test scripts/test-app-store.mjs
bun run app-store:validate
```
