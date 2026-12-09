# Paeonia

Pronunciation: pay-OH-nee-uh

Paeonia is a private relationship app for couples who want to feel close through distance: a private place for the two of you. It is named after the botanical genus for peonies, one of the founder's favorite flowers. The site is `paeonia.no`.

Long-distance relationship apps often mean well but fail in practice: unreliable widgets, broken streaks, lost content, weak polish and shallow daily prompts. Paeonia promises the opposite. It helps a couple feel present in each other's day without a full conversation, keep small shared rituals across busy schedules and time zones, keep their memories, notes, photos and milestones, and find something meaningful to do together. It never loses private content or breaks the couple's state. The `paeonia-product` skill holds the product rules.

## Repository layout

| Directory | What it holds |
|---|---|
| `ios/` | The iPhone and iPad app, its widgets, extensions and tests, and the App Store metadata (`ios/app-store/`) |
| `backend/` | The Convex backend (`convex/`), the question catalog (`questions/`), game word lists and topics (`games/`), and their scripts |
| `relay/` | The Cloudflare Worker for live rooms (drawing, games, presence), the map proxy and the app's status switch |
| `marketing/`, `functions/` | The `paeonia.no` site and its Pages Functions, which the root `wrangler.toml` deploys to Cloudflare Pages |
| `scripts/` | Developer tools: builds, tests, devices, deploys and App Store uploads. Each explains itself with `--help` or its header |
| `design/`, `artwork/` | Brand, app icon and avatar frame sources |
| `video/` | The promotional film and App Store previews |
| `docs/` | The docs below |

## Docs

Each doc holds what the code can't say: decisions and their reasons, outside constraints, measurements, and steps that need a person or a device. Agents reach them through the skills in `.agents/skills/`.

- [Implementation map](docs/implementation-map.md): which code a screen's name means.
- [Calling](docs/calling.md), [view-once](docs/view-once.md), [game audio](docs/game-audio.md) and [`docs/games/`](docs/games/), one doc per game plus the hub artwork: feature decisions.
- [iOS architecture](docs/ios/architecture.md), [design](docs/ios/design.md), [developer scenarios](docs/ios/developer-scenarios.md), [verification](docs/ios/verification.md) and [the developer's devices](docs/ios/devices.md).
- [Hosted deployment](backend/docs/hosted-deployment.md), [games and relay](backend/docs/games-and-relay.md) and [the site's contract with the app](docs/marketing-app-contract.md).
- [Release checklist](docs/release-checklist.md), [App Store Connect](ios/app-store/README.md), [the App Review recording](docs/app-review-recording.md) and [the accessibility release gate](docs/accessibility-report.md).
- [Privacy and data export](docs/privacy-and-data-export.md), and the GDPR records in [`docs/legal/`](docs/legal/).
- [`TODO.md`](TODO.md): follow-up work that blocks no release.
