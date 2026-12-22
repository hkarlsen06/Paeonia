# Record a private Paeonia candidate

Optional evidence that ties one signed build to its source. An App Store submission does not need it.

Run on a trusted Mac with the signed source checked out, a clean working tree and the intended commit signer already trusted by Git. Use local files. The tool reads the retained distribution-signed device app and runs Git and codesign checks. It never builds, signs, uploads or publishes anything.

Keep the app, recipe, test evidence and record outside the checkout. The recipe should describe the actual build configuration, commands and toolchain. Keep the test commands, results and open findings with the evidence. Omit credentials, personal information and user content. Use ordinary files and direct paths without links or `..`. Set `CASE` to the absolute path of an existing private directory.

```sh
umask 077
scripts/encryption-proof/release-record "$CASE/PaeoniaApp.app" \
  --recipe "$CASE/recipe.txt" --evidence "$CASE/test-results.txt" \
  --evidence "$CASE/device-checks.txt" > "$CASE/record.json"
```

Keep the JSON only on success. Use a fresh output file. Repeat the same command with `--check "$CASE/record.json"` and **without the redirection** to compare against the retained bytes. Each evidence file contributes one SHA-256 digest. The tool checks neither the contents of the evidence nor the test conclusions.

A `.xcarchive` also works when it contains a distribution-signed PaeoniaApp. Only the app tree is fingerprinted. A development-signed archive cannot satisfy that check. A candidate must match the release build-number format, exact Git revision stamp, production endpoint, app and three extension identities, arm64 iOS deployment, SDK, Xcode, distribution signature and expected signed capabilities. The SwiftPM, backend, relay and workspace locks must match the commit. The app tree digest covers resources, signatures and nested bundles. Each component also has an executable digest.

For a local simulator or unfinished checkout, run `scripts/encryption-proof/release-record --draft "$APP"`. Drafts skip signing checks and always say `draft_only`. Run `python3 -B scripts/encryption-proof/test_release_record.py` for offline fixture tests with simulated Git and signature results.

The `uses_non_exempt_encryption` field reports the app’s actual Boolean declaration. A null value means no answer is embedded. Review the [upload requirements](encrypted-review.md) separately.

The JSON is an unsigned local record. A signed app can carry a source stamp without having been built from that source. Ask an independent builder to compare the inputs and outputs. Apple can change packaging and produce device-specific variants. This record establishes no App Store binary match, reproducibility, approval, notarization or independent audit.
