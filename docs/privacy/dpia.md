# Data protection impact assessment

GDPR Art. 35. Version 1 was written on 18 November 2026, before launch. Version 2, 21 November 2026, adds the measures from the privacy review that day. Version 3, 22 November 2026, adds the weather where the partner is, the partner's battery and the widget photo. Version 4, 25 November 2026, moves the weather lookup from the phone to the server. Version 5, the same day, shows the partner when the person was last in the app, and lets a person report a problem to the developer from the app. Version 6, 9 December 2026, closes the open point on development copies of the data. Version 7, 10 December 2026, moves the server from one.com in Leipzig to Gigahost in Sandefjord, Norway. Version 8, 14 December 2026, assesses the end-to-end encrypted build meant as the first public release. This revision covers 1.0.0, build 20261219.1323. Version 9, 25 December 2026, covers the first release after 1.0.2. The partner's opened answer to the daily question stands on the Us tab until the next question, and the person can hide it. The widgets keep the couple's dates for up to 14 days instead of 24 hours. Someone whose partner has not joined yet can write a letter that stays encrypted on that phone until they give it. The conclusion is unchanged. The controller signed version 7 on 11 December 2026. It remains the signed assessment until the controller signs a later version.

The controller is Hjalmar Karlsen, Storgata 61, 0182 Oslo, Norway, contact@paeonia.no. He runs Paeonia as a private person. Paeonia has no data protection officer. Art. 37 asks for one only where sensitive data is processed on a large scale, and Paeonia has no users yet.

[The record of processing](processing-record.md) lists every purpose with its data, legal basis, processors and retention, so this assessment does not repeat it. Paths are relative to the repository root.

## Why an assessment is needed

Datatilsynet's list of processing that always needs an assessment includes location data together with at least one other criterion. Paeonia shares a partner's precise location and meets two more of the EDPB's criteria (WP 248 rev.01):

- Highly personal data. Couples share private messages, photos, voice messages and calls. Flirt answers can say something about a person's sex life, which is a special category under Art. 9.
- Vulnerable people. Paeonia allows 16 and 17 year olds, and one partner in a couple can be under the other's control.

Paeonia does no profiling, makes no automated decisions, shows no advertising, and buys or sells no data. It is not large scale.

## The processing

Paeonia is an iOS app for two people in a relationship. One invites the other with a code, and the two get a private space. There are no public profiles, no search for other people and no content that anyone outside the pair can see.

It processes the account, what the couple shares (answers, messages, photos, videos, voice messages, memories, letters, drawings, game moves), the latest location of each partner who turned sharing on, call history with a short technical report, asks to talk, asks for location and planned calls, whether a person shows as busy to their partner, whether a partner has the app open and when they last left it, purchases, usage statistics after the person says yes, reports and blocks, and the problem reports a person sends to the developer. Paeonia uses this data to let the two people keep in touch, provide support and keep the service working. Optional usage statistics help the operator find bugs and decide what to improve.

The app protects private content on the phone before upload. Since 2026-12-17 the hosted service refuses private content from any account that has not enrolled. See [encrypted accounts](../backend/operations.md#encrypted-accounts).

The database and the application run on a virtual server rented from Gigahost, in one of its own data centres in Sandefjord, Norway. We deleted the database copy on our old one.com server in Leipzig, Germany, on 21 December 2026. Files are in Cloudflare R2 buckets in the EU jurisdiction (`docs/backend/operations.md`, "Hosted deployment"). Clerk handles sign-in and keeps identity data in the USA. PostHog stores usage statistics in Frankfurt. Live drawing, games and call setup pass through a Cloudflare Worker that stores nothing and forwards only sealed frames for an encrypted couple (`relay/src/sealed.ts`). Apple delivers pushes, and Apple Weather gets weather lookups from the partner's phone. The controller is the only operator.

## Necessity and proportionality

### Shared content

The content is the service, so storing it rests on the agreement with the person. The phone encrypts it before upload, and the server refuses a write that is not sealed and signed by an approved device of its author (`requireSealed` in `backend/convex/lib/encryption.ts`). The operator, and anyone who reads the database, the file store, the logs or the backups, gets encrypted copies. `scripts/encryption-coverage.json` classifies every stored field.

- **Encrypted.** Messages and reactions, notes, story captions, letters, daily and Flirt answers with the options and people chosen, first-day drafts, memory titles, places and notes, the titles of countdowns, planned calls and the together list, visit places, display names and nicknames, the latest location, the battery and busy status, every photo, video, voice message and drawing with its description, and the words, guesses, bets, hidden choices and places in games (`docs/games/`).
- **Readable to the server.** Account and device ids, who is paired with whom, when each thing happened, birthdays, the relationship start date, dates of countdowns, visits and memories, call plans, time zones, when quiet periods end, which question or topic was offered, the answer type, the delivery rule and time of a letter (for an "Open when" letter, that it waits for a moment, but not which one) and when it was opened, the kind and size of each file, read and delivery state, streaks, game turns, moves, scores and distances, call times and lengths, and purchases. These can still say a lot about a relationship. So can what a person sends the operator on purpose: problem reports, report evidence and email, which are not end-to-end encrypted.
- **Held back until a moment.** A partner's daily answer, a letter before it arrives or is opened and a game secret before its reveal are encrypted for the couple, but the server decides when to hand the locked copy over. A dishonest server could hand it over early. It still could not read it. The line on the envelope of an "Open when" letter is not held back: the partner gets it, encrypted, as soon as the letter is sent, and the author chooses it knowing that (`docs/features/open-when-letters.md`).
- **Keys.** Installation secrets stay in the device-only Keychain. The person's recovery secret can synchronize through their iCloud Keychain. A local Keychain entry cannot prove delivery to other devices. A private invitation can authenticate both account keys on first pairing. Someone with the complete message could redeem it. Exposure includes the chosen messaging service, a pasted copy and other apps that may handle the same URL scheme. Send it only to the intended person. Keep the invitation out of web links, analytics, logs and synced Keychain items. If a phone cannot independently confirm the other key, a person must compare the 32-character code by voice or QR. Either person can repeat that comparison later. Neither check identifies everyone with access to the phones or Apple Accounts. See the [key and recovery model](../backend/encryption.md).
- **Search, widgets and pushes.** Search runs on the phone, and a repository rule keeps Search off the network. The app prepares encrypted widget previews on the device. The system may keep an older preview visible. Widgets show countdowns with their titles, birthdays, visits and the day the couple got together for at most 14 days after the app last saved them on that phone. The battery level shows for at most 24 hours, and distance, weather and local time for at most one hour. The widget can open the files only while the phone is unlocked and App lock is off, and deletes them when it learns that nobody is signed in or that there is no active couple. A phone that was offline when the relationship ended, or when the partner deleted a date, can show the old dates within the 14 days (`ios/PaeoniaShared/LockScreen/WidgetSavedDates.swift`, `ios/PaeoniaShared/LockScreen/WidgetPrivateDetails.swift`). Notifications use fixed text, and a date reminder says which kind of day it is, such as a birthday. The name is off by default. A person can turn on their partner's name, and then the phone puts it in after the push arrives (`ios/PaeoniaNotificationService/NotificationService.swift`). The server learns only that the setting is on. Delivery and navigation still reveal the type of event and identifiers, which can include the question or game.

**What remains.** A compromised endpoint or malicious update could disclose data. An outside audit remains open. Internal automated checks do not replace it.

Retention limits how much there is to read. Content is hidden from both partners when the relationship ends and deleted about 30 days later (`backend/convex/lib/relationshipEnd.ts`, `backend/convex/lib/relationshipCleanup.ts`), notes are deleted after 24 hours (`backend/convex/stories.ts`), and push and retry records after 30 days (`backend/convex/retention.ts`).

### Partner location sharing

Location is the most intrusive part, so it is optional, off until each person turns it on, and rests on consent. `location:update_location_sharing_preference` stores the consent text version with the choice (`backend/convex/location.ts`).

- The server holds one encrypted position per person and no history. Each new position overwrites the last. Retry records hold no position either (`backend/convex/location.ts`, `backend/convex/lib/locationProtection.ts`).
- Sharing is mutual. A person who has not turned it on, or who paused it, does not see the partner (`get_partner_location_visibility`).
- Sharing while the app is closed is a separate switch that is off until the person says yes to its own question (`updates_while_closed`, `offerUpdatesWhileClosed` in `ios/PaeoniaApp/Services/Location/LocationUpdateController.swift`). Turning sharing on does not turn it on.
- The question before sharing starts says that the position is exact, that the partner sees the latest one and how old it is, that the sender's phone can report a meeting to deliver a waiting letter, and where to pause or stop (`ios/PaeoniaApp/Features/Location/LocationSharingPrimerView.swift`). Its two buttons look the same, so neither answer is pushed.
- Turning sharing off deletes the stored position at once (`deleteLatestLocationForUser`). It works without a subscription, from the paywall's privacy sheet, because it takes a consent back (`update_location_sharing_preference`).
- The phones calculate distance. The server records no new days together from encrypted positions. It can retain dates from planned visits and older test builds for 45 days (`backend/convex/lib/together.ts`, `backend/convex/retention.ts`). A letter for the next meeting arrives when the author's approved phone reports that both latest positions are under 1 km apart, while both share and neither paused. The server checks the signatures and times. It learns that a phone reported proximity. It cannot check the positions or whether the couple met (`backend/convex/lib/locationProtection.ts`). A qualifying planned visit can also trigger delivery at 20:00 in the recipient’s time zone on the first day, even when sharing is off (`backend/convex/letters.ts`).
- While both share and neither paused, the viewer's phone asks Apple Weather (WeatherKit) for the weather at the partner's last position, rounded to two decimal places, about a kilometre (`ios/PaeoniaApp/Services/MemberStatus/PartnerWeather.swift`). The server stores no weather. Apple gets the rounded position and the viewer's IP address as its own controller, as with Apple Maps, and no Paeonia account. The question before sharing says Apple Weather gets a rough location, and its text version is `location-sharing-v4`. The weather says roughly what the climate is where someone is, which is far less than the position the partner already sees.

A precise position is more than a distance needs. It is precise because the map is what the person asks for when they turn sharing on. A coarser option would lower the risk and is not built.

### Flirt and other intimate content

Flirt is one topic of questions about attraction. Explicit consent under Art. 9(2)(a) is the only ground that fits, so the app asks the first time a person opens a private topic and stores the yes with the version of the text they saw (`set_private_topics_consent` in `backend/convex/topics.ts`). The answers are encrypted like other content, so the server holds the consent but cannot read what was written. The server refuses an answer in a private topic without it (`submit_topic_answer`). The switch under Privacy and safety takes the yes back and deletes what the person wrote there, with or without a subscription (`deleteOwnPrivateTopicAnswers` in `backend/convex/lib/privateTopics.ts`). The rest of the paid app works without Flirt, so the consent is freely given.

Elsewhere a person can write about their health, beliefs or love life in a message. Paeonia does not ask for that, does not analyse it, and stores it only to show it to the partner, as the privacy policy says. A consent step before every message would protect nobody.

### 16 and 17 year olds

Paeonia is for people aged 16 and older. The age threshold addresses consent under Art. 8 in the EEA. The terms also require any permission needed to enter an agreement where the person lives. Flirt's questions would not be appropriate for anyone younger.

The sign-in step states that the person is 16 or older and accepts the terms (`ios/PaeoniaApp/Features/Auth/Welcome/WelcomeSignInStep.swift`), the account stores which terms those were (`accepted_terms_version` on `users`), and the App Store rating is 16+. Paeonia checks no ID. A real age check would take an identity document from every user to keep a few people out, which is more data than the risk justifies. An account that belongs to someone younger is deleted when Paeonia learns of it.

A person meets nobody in Paeonia except the one they invited. There are no ads, and usage statistics stay off until the person says yes, as ekomloven § 3-15 requires (`backend/convex/analytics.ts`).

### Usage statistics

PostHog can link feature use and errors to the account. The encrypted build limits screen and action names to a fixed list. It reports selected failed requests and failures that required replacing an unreadable local database. Diagnostics include error codes and stack traces. They exclude request contents and the original error text. Automatic crash capture and screen recording are off (`PaeoniaAnalytics`, `AnalyticsPolicy`).

On upgrade the app clears any unsent events and crash reports from earlier builds before starting PostHog. Reports already sent follow the same deletion rules as usage statistics in [row 10 of the processing record](processing-record.md).

### Calls and safety records

Calls are never recorded. Call setup is sealed and signed for the partner's approved devices, and the server sees who called whom, when and for how long (`docs/features/calling.md`). The connection report holds no content and no location, and is deleted after 30 days (`backend/convex/calls.ts`, `backend/convex/retention.ts`). Reports and blocks rest on Paeonia's legitimate interest in a safe service, and are kept three years after a case closes so that a repeated pattern can be seen (`prune_kept_records` in `backend/convex/retention.ts`).

### Problem reports

A person can report a problem from the You tab even with usage sharing off (`backend/convex/problemReports.ts`). This is support under the agreement with the person. The operator can read the message, the screenshots the person chooses and the app and device details that go with them. The report is not end-to-end encrypted. Before sending it, the person can review the exact values for this draft, including accessibility settings and how notifications appear (`ProblemReportDetails`). These details stay the same if they retry.

The phone removes location, time and camera metadata from each screenshot (`CleanPhotoJPEG`). The warning explains that the operator can still see everything in the picture, which may include the partner's messages or photos. The admin area gives the operator a signed link to each screenshot for 15 minutes. The person who sent the report can get it and the screenshots through "Download my data". Paeonia deletes the report and queues its screenshots for deletion a year after closure or sooner with the account. The person chooses each screenshot, so the risk of exposing the partner's data is low.

## Risks to people and the measures built

| Risk | Harm to the person | Likelihood after the measures | Remaining risk |
| --- | --- | --- | --- |
| Coercive control between partners | Serious | Possible | Medium |
| A breach of intimate content | Severe | Unlikely | Medium |
| A reported partner finds out | Serious | Unlikely | Low |
| IP address exposed in a call | Limited | Unlikely | Low |
| Losing the keys | Serious | Unlikely | Low |

### Coercive control between partners

A controlling partner can use a couples app to watch where the other is, when they are online and what they do. Paeonia's own features create this risk, and a 16 or 17 year old with an older partner is the person most exposed to it.

- Nobody can turn location sharing on for their partner. The server takes the person from the session, never from an argument (`backend/convex/location.ts`).
- A person who shares can ask a partner who does not (`backend/convex/locationAsk.ts`). The ask turns nothing on. "Share location" opens the same explanation as before any sharing, and the partner's own signed consent is still needed. "Not now" looks the same and is as easy to tap. The asker is never told about it: their ask stays open for 24 hours and then runs out, exactly as if nobody had seen it, and their data export leaves it out. To limit pressure, one ask can be made at a time, and the next one 7 days after the last ran out, a date that does not move with the answer. Someone whose sharing is paused still has it on, so nothing offers to ask them and the pause stays hidden.
- A person can pause sharing for 1 hour, 4 hours or until morning. The partner is not told, but can notice. The map keeps the last position and its age, the same as when a phone has no signal (`paused_until` in `backend/convex/schema.ts`, `get_partner_location_visibility`). The weather and the local time disappear at once, which they do not do when a phone has no signal. The text under the pause button says that the partner can notice, and that the last position still shows, before the person pauses (`settings.location.pause.footer`).
- The partner's local time is hidden while the person does not share their location, because a time zone says roughly where someone is (`get_call_context` in `backend/convex/calls.ts`, the "Their time" Lock Screen widget through `get_lock_screen_state`, the partner's status sheet on the Us tab through `memberStatus:get_partner_status`, all by `shownPartnerTimeZone` in `backend/convex/lib/locationPause.ts`, and `get_letter_delivery_options` and the arrival times of the author's own morning and next-meeting letters in `backend/convex/letters.ts`, which "Download my data" leaves out of those letters altogether). Calls, the widget and the status sheet also hide it during a pause. Letters show it during a pause, because a letter's author must not learn of the pause.
- "Show when I'm here" turns presence off for both partners, including when each was last in the app (`set_shows_presence` in `backend/convex/appPresence.ts`). Changing it either way deletes both stored times, so a person who hides and shows again cannot read when the partner was last in the app while they could not be seen back.
- Either partner can leave, block, or report and leave at any time. The shared space closes for both at once, and a block stops the two from pairing again (`backend/convex/lib/relationshipBlock.ts`, `backend/convex/pairing.ts`).
- An ended relationship comes back only if both say yes, and never after a block or a report (`backend/convex/lib/relationshipRestore.ts`).
- Settings show the installations the server identified as approved at the last check. Removing other devices rotates keys and requires another partner check. A person can revoke Paeonia access immediately. The new recovery secret stays off iCloud Keychain until someone explicitly confirms trust on a current installation and chooses to save it. Remove the lost phone from the Apple Account before that save. Copies on a lost device and information it already displayed can remain. An offline device learns about the change when it reconnects. A device on a slow connection can show what it saved until the server answers.
- A partner can help a person back in only by approving a device the person signed in on, and that returns only what the two already shared and the keys to letters the partner wrote that the person has not opened (`scope` on `encryption_requests`). The server withholds those letters until they arrive or, for an "Open when" letter, until the person opens them.
- "Download my data" never contains what the partner wrote, uploaded or where they were, so it cannot be used to pull the partner's data out (`backend/convex/lib/dataExportRegistry.ts`).

**What remains.** Paeonia cannot stop a partner from demanding that sharing stays on, or from taking the phone. It also cannot hide a pause from a partner who watches closely, because the weather and local time disappear, and because someone who is in the app with an old position has paused or blocked their location. The app says that the partner can notice. The risk stays medium because the harm is serious where it happens and the app cannot see it.

### A breach of intimate content

Messages, photos and Flirt answers could reach other people through a break-in on the server, a leaked link, a processor, a lost phone or a lock screen. Photos that 16 and 17 year olds send each other would be the worst case.

- Encryption. A break-in on the server, the file store or a backup gets encrypted content and the readable metadata listed under "Shared content".
- Access. The server identifies a person from the session. Access to a couple's private content depends on membership, blocks and the subscription rules for that action (`backend/convex/lib/auth.ts`, `backend/convex/lib/access.ts`).
- Files. No file has a public address. The app gets a link signed with HMAC-SHA256 that works for 1 to 60 minutes, and the link stops working when the file is removed or the relationship ends (`get_media_signed_url` and `get_media_serve_target` in `backend/convex/media.ts`, `backend/convex/lib/mediaAssetState.ts`).
- Pushes. A push may carry only the fields listed for its kind, and never something a person wrote (`NOTIFICATION_PAYLOAD_FIELDS` in `backend/convex/lib/notifications.ts`). It also names nobody and carries no emoji, and a Live Activity shows the game and whose turn it is without a name (`backend/convex/lib/notificationPrivacy.ts`, `backend/convex/pushQueue.ts`). A call ring carries no name either, so it shows Paeonia unless the person linked a contact card. With the name setting on, the partner's name sits in a file in the App Group that opens after the first unlock since a restart, so a locked phone can show it. The file is left out of backups, and turning the setting off, signing out, leaving or losing access deletes it (`ios/PaeoniaApp/Services/Notifications/PartnerNameNotifications.swift`).
- The operator's tools. The in-app admin area searches accounts, bans and lists open reports with the reporter's note. It never shows relationship content or an encrypted account's name, and it logs each ban (`backend/convex/admin.ts`). The database dashboard is reachable only on the private network (`docs/backend/operations.md`, "Hosted deployment").
- The relay stores nothing, accepts only a 60-second signed ticket from the server, and runs in the EU jurisdiction (`relay/src/index.ts`, `relay/src/room.ts`, `backend/convex/lib/liveTicket.ts`).
- Guessing. Invite code tries are rate limited per person (`backend/convex/lib/rateLimits.ts`), and the server stores a code only as a hash made with a server secret (`hashPairingInviteCode` in `backend/convex/pairing.ts`).
- The phone. Signing out, leaving and account deletion clear the local store, caches, the map's tile cache, widgets and the Spotlight index (`ios/PaeoniaApp/Storage/Privacy/LocalPrivacyPurgeService.swift`). A phone also clears itself when the server says the account was deleted on another phone, but never when a session merely expires (`AccountDeletedSignal` in `ios/PaeoniaApp/Services/Auth/AuthService.swift`). That signal reaches a phone at launch, or within the 15 minutes its last token is valid. A phone that stays closed longer keeps the data until someone signs in on it, which clears it. The Spotlight index also empties when the couple loses access (`ios/PaeoniaApp/Features/Siri/Foundation/SiriEntityIndexer.swift`). The chats given to Spotlight and Siri leave private topics out (`ios/PaeoniaApp/Features/Siri/Messages/SiriChats.swift`). The optional app lock asks for device authentication. The notification extension strips the text of earlier mutable alerts and does not give Siri a message (`ios/PaeoniaNotificationService/NotificationService.swift`). Background sync can use the local store after first unlock. Story and mail caches, offline approvals and export files use complete file protection. So does a letter written before the partner joins, which stays in one encrypted file on that phone until its author gives it to the person who joined (`docs/features/waiting-letter.md`). Widget previews also need a separate local key. The widget cannot open them while App lock is on (`ios/PaeoniaShared/WidgetProjection.swift`). iOS lists calls in the Phone app's Recents, as for any calling app.
- People nearby. Once both have answered the daily question and the person has opened the partner's answer, its words stand on the Us tab until the next question, where someone beside them can read them. An unopened answer and a private topic never show there. A photo or recording shows only as a word, with any caption. A message in the question's chat shows only until it is read. The person can hide the words on their phone until the next question, and the partner is not told. App lock, which is off by default, covers the app when the person leaves it (`DailyQuestionExchange`, `AppLockModel`).
- The server. A firewall lets only Cloudflare reach the web server and keeps every other port off the internet, and SSH listens on the private network only. The watchdog emails the controller on an SSH login from outside the private network, a change to SSH keys, sudo rules, login accounts or secret files, a new public port, and a database export nobody announced. The database files, keys and credentials on the server are readable by root only. The offsite backups are encrypted with a key of Paeonia's before upload, and the key is kept on the server and on the controller's Mac, in a folder that iCloud Drive syncs (`/srv/backup/README.md` on the server, `docs/backend/operations.md` under "Hosted deployment"). A T3 Code server on the same machine is a second way in: the controller reaches it through a Cloudflare tunnel, and it runs commands as the server's administrator. T3 Code controls who reaches it, not the private network.
- Retention. Content goes about 30 days after a relationship ends, and location, the battery and weather, hearts, nicknames and call reports go at once (`endRelationshipForPair` in `backend/convex/lib/relationshipEnd.ts`). Account deletion removes the profile, devices and location in one step and the identity at Clerk after it (`backend/convex/accountDeletion.ts`). It no longer waits for PostHog, whose delete is retried on its own and emails the operator when it keeps failing (`backend/convex/lib/analyticsDeletions.ts`). Self-hosted Convex leaves a deleted file in R2. The next successful hourly or nightly cleanup removes it. Unreferenced objects such as old search pieces must be a day old and no longer named by any retained database revision (`/srv/backup/prune-r2-orphans.py`). Runtime upgrade copies expire after 10 days and server logs after 30. A [restore](../backend/operations.md#restore-safety) can reinstate a relationship or a removed phone, so the operator keeps it isolated until deletions and current access have been reconciled. After a restore from a backup, accounts deleted since the backup are deleted again (`reconcile_deleted_clerk_users` in `backend/convex/accountDeletion.ts`).

**What remains.** One person has full access to the server and ships the app, the metadata and support data listed under "Shared content" stay readable. The database is on one rented server. The server's disk is not encrypted inside the virtual machine. Encrypting it there would not keep the host out, because the key would sit in the same machine's memory, so physical security rests on Gigahost's processing agreement and on the data centre Gigahost runs itself. Development backends on the controller's Mac hold no rows or files from the hosted deployment, only made-up test accounts and the question catalog, and they make their own secrets except the live relay's (`scripts/local-backend`). The copies an earlier version made were deleted on 9 December 2026, and a development backend from that version is deleted on its next start.

### A reported partner finds out

A person who reports a partner may be at risk if the partner learns of it.

- A report ends the relationship, and the partner's records read as an ordinary leave. Only the server and the reporter's own records hold the real reason (`REASON_FOR_PARTNER` in `backend/convex/lib/relationshipEnd.ts`).
- The safety warning on a later invite shows only to the person who reported (`hasSafetyWarningFor` in `backend/convex/pairing.ts`).
- The reported person's data download leaves out the report, the snapshot, the operator's notes, the safety flag and the reason the relationship ended (`backend/convex/lib/dataExportRegistry.ts`).
- The push about a new report goes to the operator only and says nothing but that a case is open (`alertAdminsOfNewCase` in `backend/convex/lib/adminAlerts.ts`).
- A content report contains target metadata and only the parts the reporter selects. The reporter reviews separate text and file choices. Selected files are sealed for the case. The retained snapshot contains their openings so the operator can read them. The operator treats these copies as the reporter's account. There is no proof they match the original. See [case handling](../backend/operations.md#handling-deliberately-shared-evidence).
- The snapshot, chosen evidence included, is deleted 180 days after the first action on it (`backend/convex/moderation.ts`).

**What remains.** The partner can guess from the timing, and they see it when the operator removes their content or closes their account. A manual answer to an access request from the reported person must leave the report out, as Art. 15(4) allows.

### IP address exposed in a call

Calls connect directly between the two phones where the network allows it, so each phone gets the other's IP address. An address shows roughly which town a phone is in.

- While a person has paused location sharing, their calls go only through Cloudflare's relay, and the partner's phone never gets their address. If the relay is unavailable the call is refused, not sent directly (`ice_server_access` and `get_call_ice_servers` in `backend/convex/calls.ts`).
- A ringing phone sends its own address only after its person answers (`docs/features/calling.md`).
- Relay credentials are made per call and revoked when it ends (`revoke_turn_credentials`).
- Only the two members of an active couple can call each other, so a former or blocked partner cannot (`start_call` in `backend/convex/calls.ts`).
- The privacy policy says all of this under "Calls".

**What remains.** A direct call can reveal a person's IP address to the other phone even if they have never shared their location or have turned sharing off. The controller accepted this on 15 November 2026, because sending every call through the relay would cost more than the risk warrants. How precisely the address can locate someone depends on their network.

### Losing the keys

With no key held by the operator, a person who loses every way back to their keys loses their content for good, and nobody can restore it.

- A person can recover through their iCloud Keychain, an approved installation or a current partner. The approving person needs the private 32-character code from the new phone. A partner can release eligible shared history, including only already released items among gated content, and the keys to unopened letters they wrote to that person. The server still withholds those letters until they arrive or, for an "Open when" letter, until the person opens them. An existing device of the same person can restore the personal key. The operator cannot do either.
- An approval names the account, the exact new device, its scope and an expiry, and works once (`backend/convex/lib/encryptionTrust.ts`).
- Setup explains that Paeonia has no spare key. Starting over needs a confirmation. A delayed personal secret or a device with the earlier key may allow a later recovery. A fresh approval can add previously shared history. Unfinished rounds that can no longer be read or scored are set aside after both partners confirm the new keys.
- "Download my data" lists what this device could not open, and says why (`unavailable.json`).

**What remains.** A person without iCloud Keychain, another device or a willing partner loses their private and shared content, and an access request cannot recover it. The controller accepted this on 14 December 2026, in choosing no recovery code and no operator key.

### Access when a key is missing

The app lists unavailable items in the export. Support must verify the requester, identify the data Paeonia can still read and review third-party information separately. Explain which items could not be opened and the recovery options that still apply. Never request a key or an approval code. Record the decision and the reasons for any omissions. See [the access procedure](data-export.md).

### Checks on 21 December 2026

Two phones on the approved TestFlight build connected directly while the receiving phone was locked. With sharing paused, both phones reported a relayed call. A separate test used a new account on an iPad and a phone without its key. The phone needed approval. After the iPad approved it, both devices appeared in the account. Removing the other device revoked the old credentials, left one approved installation and sent the phone back to sign-in. The test account was then deleted. This check does not establish that offline copies disappear or that iCloud delivers a key to every device.

## Conclusion

With the measures above, no risk stays high. Two stay medium. Control between partners is one, which no app can rule out. A breach is the other. Encryption keeps content out of one, but the metadata and the support data stay readable, and the encryption has had no independent review. Prior consultation with Datatilsynet under Art. 36 is not needed. Its one condition, that development copies of the data end (under "A breach of intimate content"), was met on 9 December 2026.

Review this assessment once a year, and before any change that stores location history, lets people outside the couple see content, lowers the age limit, adds a processor, makes something readable to the server that is encrypted now, or changes the ways back to the keys.

## To confirm or sign outside the repository

- **Data processing agreements.** PostHog's was signed on 17 October 2026, and the controller keeps the signed copy. Gigahost's was accepted in Gigahost's portal on 10 December 2026, and the controller keeps the signed copy. Gigahost uses no sub-processors and must give notice before it adds one (clause 6), moves no data out of the EEA without an instruction or a lawful basis (clause 9), and deletes the data after the customer has exported it when the contract ends (clause 11). Clerk's and Cloudflare's apply automatically with their service terms. The controller keeps the confirmation of one.com's processing agreement for the period before the deletion in Leipzig. The mail for contact@paeonia.no and support@paeonia.no goes to iCloud Mail, and Apple offers no processing agreement for iCloud+. The controller accepts that for a one-person support inbox and moves the two addresses to a provider with an agreement if support grows.
- **Transfers to the USA.** Clerk, Inc., PostHog Inc and Cloudflare, Inc. are active on the EU-US Data Privacy Framework list (checked 18 November 2026). Apple Inc. gets the weather lookups from the viewer's phone: a position rounded to about a kilometre and the phone's IP address, with no Paeonia account, under the Apple Developer Program License Agreement. Paeonia treats this as a transfer of pseudonymous data with low risk. Apple's own Data Privacy Framework entry was not confirmed on 25 November 2026. Check it, and these, at each yearly review.
- **App Store Connect privacy answers.** They must match the privacy manifests (`ios/PaeoniaApp/Resources/PrivacyInfo.xcprivacy`) and the record of processing.
- **Age rating.** App Store Connect showed 16+ for Norway, the United States and the United Kingdom on 21 December 2026.
- **EU trader status.** App Store Connect showed an active declaration as a non-trader on 21 December 2026. Confirm that it applies to the subscription business before distributing in the EU. If the declaration changes, review the contact details Apple will verify and publish.
- **Accounting law.** Apple is the seller of every purchase, so Paeonia's per-person purchase rows are not bookkeeping records. They are kept three years after the purchase year to answer a claim (foreldelsesloven § 2). The controller's own books rest on Apple's payout reports, which are kept outside the app for as long as bokføringsloven requires.
- **The backup key on the Mac.** It sits in a folder that iCloud Drive syncs. Turn on Advanced Data Protection for the controller's Apple Account, so Apple cannot read it.
- **Version 8.** Before signing, have counsel review how an access request is answered when no device can open the data, and the risk ratings for a breach and for losing the keys.
- **Independent security review.** Have someone outside the project review the encryption before any wider claim than this assessment makes.
- **Terms and notices.** The English and Bokmål terms carry the same 16 December 2026 date that Paeonia records at sign-in. Approval of a key conveys no acceptance of new terms.

## Controller approval for version 9

Controller: Hjalmar Karlsen

Date: __________________________

Signature: ___________________________________________
