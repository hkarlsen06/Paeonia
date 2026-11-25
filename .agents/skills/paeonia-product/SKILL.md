---
name: paeonia-product
description: Paeonia's product rules. Use when designing or changing a feature, screen, entry point, onboarding, paywall, sign-in, notification, badge, streak or analytics.
---

# Paeonia product rules

Paeonia is an iOS-first private relationship app for couples who want to feel close through distance. It puts reliability, polish, privacy, local-first behavior and small daily rituals first.

## Subscription

- Paeonia has no free tier. A couple uses the app only while one partner has an active subscription (or a grant). Without one, the app shows the paywall and nothing else.
- One subscription covers both partners. The invited partner joins through the inviter's code without paying (`coupleHasEntitledMember` in `backend/convex/lib/access.ts`).
- Every feature is included in the subscription. Do not ask whether a feature should be free or premium, and do not add per-feature paywalls or feature limits for unpaid users.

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

## Unfinished features

- Do not wire up placeholder states for features that are not finished, such as a button that shows "Coming soon", a stub alert, an empty screen, or a no-op handler, unless we explicitly plan to ship the feature in that interim state.
- Such placeholders are not free: they get replaced with the real implementation during normal development before release, so the interim state becomes dead code the developer has to find and remove later.
- If a feature is not ready to wire up, leave it unwired rather than adding a fake destination. Prefer not adding the entry point yet, or stop and ask how the developer wants the unfinished feature surfaced.
- If a temporary placeholder is genuinely wanted, confirm that intent first, and only then add it.
