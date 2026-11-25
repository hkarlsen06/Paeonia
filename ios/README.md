# Paeonia iOS

The Xcode project for the app, the widget, the notification service extension, the Siri call extension and the tests. Agents load the `paeonia-ios` and `paeonia-ios-checks` skills.

The `App` and `Scenarios` schemes and both Xcode wrappers run `scripts/generate-ios-build-number.sh` before Xcode evaluates the build. The generated `ios/BuildNumber.xcconfig` stays git-ignored. Do not commit a build number or replace it with a static `CURRENT_PROJECT_VERSION`.

The `Scenarios` scheme opens production screens with deterministic local state, without accounts, purchases or the hosted backend. [docs/developer-scenario-harness.md](../docs/developer-scenario-harness.md) has the rules for adding one.
