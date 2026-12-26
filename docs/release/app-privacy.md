# App Privacy answers

These are the answers for App Privacy in App Store Connect for the end-to-end encrypted 1.0.0. They follow Apple's [App privacy details](https://developer.apple.com/app-store/app-privacy-details/) as read on 2026-12-17 and the code on `main` after `refactor/remove-legacy-compat`. Line numbers are from that branch's tip, `ce19dc25d`. Check them again when a feature sends something new off the phone, and change the [privacy manifest](../../ios/PaeoniaApp/Resources/PrivacyInfo.xcprivacy) with them.

## How Apple's rules apply

- Apple counts data as collected when it leaves the phone and the developer or a partner can read it, or keeps it "in a readable form", for longer than it takes to answer the request. The server refuses private content that the phone has not sealed ([`requireSealed`](../../backend/convex/lib/encryption.ts), line 117), and Paeonia holds no key to open it. So these are not collected: messages, answers, photos, videos, voice messages, drawings, letters, the shared location (`sealed_fix`, [schema](../../backend/convex/schema.ts) line 875), battery, the name set in Paeonia (line 1574), nicknames, profile photos ([inventory](../../scripts/encryption-coverage.json) line 1152), Flirt answers and private game choices.
- Apple says "You are not responsible for disclosing data collected by Apple." Apple Weather and Apple Maps lookups, push delivery and App Store payments are Apple's to declare.
- A report can include a readable copy of a message, answer, letter, photo, video or voice message. Reports are rare and the reporter turns on each copy, but Apple's optional disclosure also needs the reporter's own name or account in the form. [The report form](../../ios/PaeoniaApp/Features/PrivacySafety/Reporting/ReportEvidenceSection.swift) shows only the partner's name, so these copies must be declared. If the form showed the reporter's account, Emails or Text Messages, Photos or Videos and Audio Data could come off the label.
- Nothing is used for tracking. Paeonia has no ads, and PostHog works out no location from the IP address ([`disableGeoIp`](../../ios/PaeoniaApp/Services/Analytics/PaeoniaAnalytics.swift), line 178).

## Answers

Answer No to tracking. Every type below is linked to the user and not used for tracking.

| Data type | Purposes | What Paeonia keeps |
| --- | --- | --- |
| Contact Info: Name | App Functionality | The name Apple or Google shares at sign-in, which Clerk keeps with the account. |
| Contact Info: Email Address | App Functionality | The sign-in address at Clerk, and the reply address of a correction request (schema line 1521). |
| User Content: Emails or Text Messages | App Functionality | Only text a reporter includes in a report. |
| User Content: Photos or Videos | App Functionality | Only photos and videos a reporter includes (`report_snapshot_assets`, schema line 381). |
| User Content: Audio Data | App Functionality | Only voice messages a reporter includes. |
| User Content: Gameplay Content | App Functionality | Turns, moves, scores and guess distances, which the server reads to keep score (`game_moves`, schema line 2209). Words, drawings, places and hidden choices are sealed. |
| User Content: Customer Support | App Functionality | Problem reports with their message, device details and screenshots (schema line 1538). |
| User Content: Other User Content | App Functionality | Dates a couple adds: birthdays (schema line 712), the relationship start (line 738), countdowns (line 933), visits, memories and planned calls. Also when a letter should arrive, which for a "when we meet" letter tells the server the phones were near each other, whether a person is busy and until when (line 895), and the reason and note in a report. |
| Identifiers: User ID | App Functionality, Analytics | The account ID. PostHog gets it only after the person agrees to share usage statistics (`identify`, PaeoniaAnalytics.swift line 200). |
| Identifiers: Device ID | App Functionality, Analytics | Each installation's ID and push tokens (`user_devices`, schema line 2040), and PostHog's random device ID after consent. |
| Purchases: Purchase History | App Functionality | App Store transactions (`storekit_transactions`, schema line 457). |
| Usage Data: Product Interaction | App Functionality, Analytics | Whether a person has the app or a chat open, and when they last left it, which the partner sees (schema line 900). Screens and actions sent to PostHog after consent. |
| Diagnostics: Performance Data | App Functionality | Call connection reports with delay, dropouts, temperature and battery (`call_reports`, schema line 1974). |
| Diagnostics: Other Diagnostic Data | App Functionality, Analytics | Device details sent with a problem report, the technical parts of call reports, and error codes with stack traces of failed requests sent to PostHog after consent. |

## Not collected

Leave these out: Health, Fitness, Payment Info, Credit Info, Other Financial Info, Precise Location, Coarse Location, Sensitive Info, Contacts, Browsing History, Search History, Advertising Data, Other Usage Data, Crash Data, Other Data Types, Phone Number, Physical Address, Other User Contact Info, Environment Scanning, Hands and Head.

- The phone seals each position before upload. The server sees only when it was taken, whether the app was open and the location permission.
- PostHog's automatic crash reports are off (PaeoniaAnalytics.swift line 181). Crash logs reach the developer only through Apple.
- Contacts, what people search for and what Search recognises in their photos stay on the phone. Pushes carry no name. For someone who turned on their partner's name, the Notification Service Extension adds it on the phone and sends it nowhere ([`NotificationService.swift`](../../ios/PaeoniaNotificationService/NotificationService.swift)).

## Entering the answers

Enter them by hand under App Privacy, or sign in to an Apple web session and use `asc`. The file format uses Apple's own tokens, so start from what App Store Connect has now:

```sh
asc web auth login
asc web privacy pull --app 6779833892 --out "$CASE/privacy.json"
# Edit the file to match the table above.
asc web privacy plan --app 6779833892 --file "$CASE/privacy.json"
asc web privacy apply --app 6779833892 --file "$CASE/privacy.json" --allow-deletes --confirm
asc web privacy publish --app 6779833892 --confirm
```

`apply` changes the published answers even before `publish`, so read the plan first.
