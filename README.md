# Paeonia

Pronunciation: pay-OH-nee-uh

> Built for two.\
> And we intend to keep it that way.

Paeonia helps couples stay close across time zones. Partners can answer a daily question, send drawings to each other's Home Screens, play games and save memories together on iPhone and iPad. The app takes its name from the botanical genus for peonies, one of the founder's favorite flowers. The site is `paeonia.no`. The `paeonia-product` skill holds the product rules.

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

A doc holds what the code can't say: decisions and their reasons, outside constraints, measurements, and steps that need a person or a device. Docs live in `docs/<area>/<subject>.md`, named in lowercase with dashes and without repeating the area. Beside code and assets there are only a `README.md` that says how to work in that folder, an `AGENTS.md`, and a `SOURCES.md` for where outside assets came from. Sources of files the app bundles sit in `docs/` instead, because a Markdown file in the app's folders would ship in the app. `scripts/check-repo-rules.mjs` enforces the layout and checks every link and doc path. Agents reach the docs through the skills in `.agents/skills/`.

| Area | What it holds |
|---|---|
| `docs/features/` | Product decisions that span the app and backend, such as calling, view-once and sounds |
| `docs/games/` | One doc per game, and the game hub artwork |
| `docs/ios/` | Where each screen lives in code, and how to build, design, test and verify the app |
| `docs/backend/` | Deploys, the server, backups and environment variables, and the game and relay seams |
| `docs/marketing/` | What `paeonia.no` must serve the app |
| `docs/privacy/` | Privacy decisions behind the data export, and the GDPR records |
| `docs/release/` | The release checklist, the accessibility gate and the App Review recording |

[`TODO.md`](TODO.md) holds follow-up work that blocks no release. [`NEXT.md`](NEXT.md) holds ideas for the next update that are still being discussed.
