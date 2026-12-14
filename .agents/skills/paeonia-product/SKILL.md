---
name: paeonia-product
description: Paeonia's product rules. Use when designing or changing a feature, screen, entry point, onboarding, paywall, sign-in, notification, badge, streak or analytics.
---

# Paeonia product rules

Paeonia is an iOS-first app for couples who want to stay close across time zones. It puts reliability, polish, privacy, local-first behavior and small daily rituals first.

Keep the slogan on two lines. Where space is tight, use the first line alone. The Bokmål second line has no final period.

> Built for two.\
> And we intend to keep it that way.

> Laget for to.\
> Og sånn skal vi ha det

Paeonia should feel private, warm, calm and premium, never like a dating app, social network, productivity tool or streak game. When a choice could go more playful or quieter, choose quieter unless the feature needs emotional emphasis. The couple's content comes first, and operational status stays quiet.

## Subscription

- Paeonia has no free tier. One partner's subscription or grant covers both (`coupleHasEntitledMember` in `backend/convex/lib/access.ts`). Without one, the app shows only the paywall.
- Every feature is included in the subscription. Do not ask whether a feature should be free or premium, and do not add per-feature paywalls or feature limits for unpaid users.
- The paywall is honest and App Review-safe. It shows the value, price, billing period, renewal terms, any trial terms, restore purchases, a manage-subscription link where it applies, and that one paying partner unlocks both. No countdowns or fake urgency.

## Sign-in

Auth uses Sign in with Apple, Google Sign-In and a 6-digit code sent by email for MVP. There is no separate sign-up page, passkey flow, password, or email magic link. A new email address gets its account by entering its first code. The production Clerk instance allows only Apple, Google and email codes, and `api.paeonia.no` trusts only it.

## Quality bar

- Make delete/export/privacy flows explicit and testable.
- The app icon badge counts only things that wait for this person (`badgeCountsForUser` in `backend/convex/lib/badges.ts`). Reminders, streaks and the trial notice never count. The developer wants badges, so keep `.badge` in the push authorization request.
- Usage statistics (PostHog) are off until the user says yes, because two legal reviews found on-by-default unlawful under ekomloven § 3-15. Session replay and GeoIP stay off.
- Onboarding makes real things instead of explaining the app. The person who starts the couple makes a start date, a first drawing and a first answer, and the joining partner unwraps them. The joiner's path stays short and about their partner, and a joiner with a code never sees the paywall. No intro carousels, and no ask for the partner's location.
- Prefer forgiving streak rules over punitive engagement mechanics.
- Make timezone behavior explicit for couple-shared rituals.
- Location keeps each partner's latest position only, never a history. It updates about once a minute while the app is open, never continuously, because a continuous feed kept GPS on the whole time (2026-11-30).

## Unfinished features

A stub alert, empty screen or no-op handler for an unfinished feature becomes dead code the developer must find and remove later. Leave the entry point out until the feature is ready, or confirm first that an interim state is wanted.
