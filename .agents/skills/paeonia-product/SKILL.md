---
name: paeonia-product
description: Paeonia's product rules. Use when designing or changing a feature, screen, entry point, onboarding, paywall, sign-in, notification, badge, streak or analytics.
---

# Paeonia product rules

Paeonia is an iOS-first private relationship app for couples who want to feel close through distance. It puts reliability, polish, privacy, local-first behavior and small daily rituals first.

Its promise is "A private place for the two of you." It should feel private, warm, calm and premium, never like a dating app, social network, productivity tool or streak game. When a choice could go more playful or quieter, choose quieter unless the feature needs emotional emphasis. The couple's content comes first, and operational status stays quiet.

## Subscription

- Paeonia has no free tier. A couple uses the app only while one partner has an active subscription (or a grant). Without one, the app shows the paywall and nothing else.
- One subscription covers both partners. The invited partner joins through the inviter's code without paying (`coupleHasEntitledMember` in `backend/convex/lib/access.ts`).
- Every feature is included in the subscription. Do not ask whether a feature should be free or premium, and do not add per-feature paywalls or feature limits for unpaid users.
- The paywall is honest and App Review-safe. It shows the value, price, billing period, renewal terms, any trial terms, restore purchases, a manage-subscription link where it applies, and that one paying partner unlocks both. No countdowns or fake urgency.

## Sign-in

Auth uses Sign in with Apple, Google Sign-In and a 6-digit code sent by email for MVP. There is no separate sign-up page, passkey flow, password, or email magic link. A new email address gets its account by entering its first code. The production Clerk instance allows only Apple, Google and email codes, and `api.paeonia.no` trusts only it. Local backends (`scripts/local-backend`) trust the development Clerk instance instead, where the test couple from `scripts/test-couple` lives.

## Quality bar

- Make delete/export/privacy flows explicit and testable.
- Be careful with notification content; avoid exposing sensitive relationship content on locked screens without a clear setting.
- The app icon badge counts only things that wait for this person (`badgeCountsForUser` in `backend/convex/lib/badges.ts`). Reminders, streaks and the trial notice never count. The developer wants badges, so keep `.badge` in the push authorization request.
- Usage statistics (PostHog) are off until the user says yes, because two legal reviews found on-by-default unlawful under ekomloven § 3-15. Session replay and GeoIP stay off.
- Onboarding delivers real value instead of explaining the app. Every step makes something the couple sees or that feeds a widget or ritual. The person who starts the couple makes things before their partner joins (start date, first drawing, first answer), and the joining partner unwraps them. Keep the joiner's path short and about their partner. A joiner with a code never sees the paywall. Do not add intro carousels or ask for the partner's location.
- Prefer forgiving streak rules over punitive engagement mechanics.
- Make timezone behavior explicit for couple-shared rituals.
- Location keeps each partner's latest position only, never a history. It updates about once a minute while the app is open, never continuously, because a continuous feed kept GPS on the whole time (2026-11-30). While the app is closed it updates only for a person who opts in. The map appears only after both partners opt in, and an old position stays on it (`LocationDisplayRecency`).

## Unfinished features

Do not wire up placeholder states for unfinished features: no "Coming soon" button, stub alert, empty screen or no-op handler. Each becomes dead code the developer must find and remove later. Leave the entry point out until the feature is ready, or confirm first that an interim state is wanted.
