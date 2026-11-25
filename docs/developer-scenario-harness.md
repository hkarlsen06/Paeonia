# Developer scenarios

The Debug-only `Scenarios` scheme opens production screens with deterministic local data and never reaches production services. The ids are in `ios/PaeoniaApp/App/DeveloperScenarios/DeveloperScenario+App.swift`. Set `PAEONIA_SCENARIO=<id>` in the scheme's environment, or in `launchEnvironment` in a UI test, to skip the catalog. An unknown id opens the catalog, never the production app. A local flow also reads `PAEONIA_LAUNCH_LINK`, such as `paeonia://recap/2026-09-14`, and starts with that link, as a push tapped while the app was closed does.

- A state scenario renders one production screen with fixed data. It may turn destructive or external actions into no-ops, but it never recreates part of the layout.
- An interactive local flow (`local-flow-*`) runs the real `RootView`, `RootViewModel`, access resolver and feature views. Only the external boundaries, such as sign-in, StoreKit, APNs and Convex, are in-memory fakes.

## Adding a feature or a scenario

1. Add state scenarios for first-frame states that differ materially: loading, content, empty, recoverable error, offline or pending, and permission denied where it applies.
2. Add the feature's real view to a local flow when the person can change it or it takes part in root routing.
3. Put external work behind a protocol, injected at the feature or root boundary. Dependencies that routed screens need go in `RootFeatureDependencies`. The local implementation is deterministic and keeps enough state for later screens to see the change.
4. Reuse the production view and view model. A developer-only copy hides real controls and drifts. If adding a dependency means copying production UI, the boundary is in the wrong place.
5. Route local writes through the production repository, queue or view-model method. Replace only the remote endpoint, platform authorization, or the opaque StoreKit or sign-in result.
6. Reset builds a fresh dependency graph. Never share scenario state through `UserDefaults`, the production local store, App Groups, the keychain or files.
7. Give important controls stable accessibility identifiers. The `paeonia-tests` skill says when a journey needs a UI test.

Before you add or change a scenario, check that it compiles only in Debug, that Convex, Clerk, StoreKit, APNs, App Groups and production persistence are unreachable from its dependency graph, that its changes show after navigation or refresh, that the production initializer keeps its live default, and that it resets and launches directly by id.
