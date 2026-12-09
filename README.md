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

[`TODO.md`](TODO.md) holds follow-up work that blocks no release.
