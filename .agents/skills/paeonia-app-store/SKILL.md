---
name: paeonia-app-store
description: App Store listing and screenshots. Use before changing the App Store description, subtitle, keywords, promotional text, screenshot captions, website screenshots or other marketing copy, or before uploading to App Store Connect.
---

# Paeonia App Store

Read `ios/app-store/README.md` before uploading anything to App Store Connect.

- Before you change the App Store description, subtitle, keywords, promotional text, screenshot captions or other marketing copy, start two research agents in parallel: a teardown of competing couples apps' listings, and ASO evidence and case studies with measured results. Judge their reports, then write the copy from what they found.
- Screenshots are real captures from the app, never mockups. The test users have profile photos. Where two avatars sit side by side, the first account (Hjalmar, looking right) sits left of the second (Elena, looking left), so they face each other. The app puts the signed-in user first, so capture signed in as Hjalmar.
- Seed screenshot content through the app's own Convex mutations as each account, in English for the English set. Website screenshots live in `marketing/static/screens/` as 780 px WebP.
- App Store screenshots come from `scripts/capture-app-store-screenshots.py` and `scripts/render-3d-screenshots.mjs`. The set for a release goes in `ios/ASConnectScreenshots/<MARKETING_VERSION>/3d/`, and `bun run app-store screenshots --replace --apply` replaces the selected screenshot sets in App Store Connect after a dry-run plan. Read `ios/app-store/README.md` before uploading. Captions say "your partner", and the renderer rejects gendered pronouns.
- Show states that sell the app: a streak around 400 days (a short streak suggests the app is not for lasting relationships) and today's question ready, not done. A Home Screen shot shows Paeonia, not iOS: a dark calm wallpaper, only Paeonia in the dock, and the page filled with Paeonia widgets.
- Any drawing on screen is simple and cute, something a partner could draw with a finger in 20 seconds, but never a stick figure. It must be original and must not echo a competitor's drawing.
- Tidex's App Store set (`../Tidex/scripts/assets/app-store/tidex-3d.json`) is the reference for phone angles. The hero has yaw and no roll, so its screen stays level with the headline. Any roll is small and has the same sign as the yaw. Phones are composed as neighbours, not by one rule. Apple's marketing guidelines forbid 3D or tilted iPhones, but App Review does not enforce that, and Tidex passed.
