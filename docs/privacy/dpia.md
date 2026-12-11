# Data protection impact assessment

GDPR Art. 35. Version 1 was written on 18 November 2026, before launch. Version 2, 21 November 2026, adds the measures from the privacy review that day. Version 3, 22 November 2026, adds the weather where the partner is, the partner's battery and the widget photo. Version 4, 25 November 2026, moves the weather lookup from the phone to the server. Version 5, the same day, shows the partner when the person was last in the app, and lets a person report a problem to the developer from the app. Version 6, 9 December 2026, closes the open point on development copies of the data. Version 7, 10 December 2026, moves the server from one.com in Leipzig to Gigahost in Sandefjord, Norway.

The controller is Hjalmar Karlsen, Storgata 61, 0182 Oslo, Norway, contact@paeonia.no. He runs Paeonia as a private person. Paeonia has no data protection officer. Art. 37 asks for one only where sensitive data is processed on a large scale, and Paeonia has no users yet.

[The record of processing](processing-record.md) lists every purpose with its data, legal basis, processors and retention, so this assessment does not repeat it. Paths are relative to the repository root.

## Why an assessment is needed

Datatilsynet's list of processing that always needs an assessment includes location data together with at least one other criterion. Paeonia shares a partner's precise location and meets two more of the EDPB's criteria (WP 248 rev.01):

- Highly personal data. Couples share private messages, photos, voice messages and calls. Flirt answers can say something about a person's sex life, which is a special category under Art. 9.
- Vulnerable people. Paeonia allows 16 and 17 year olds, and one partner in a couple can be under the other's control.

Paeonia does no profiling, makes no automated decisions, shows no advertising, and buys or sells no data. It is not large scale.

## The processing

Paeonia is an iOS app for two people in a relationship. One invites the other with a code, and the two get a private space. There are no public profiles, no search for other people and no content that anyone outside the pair can see.

It processes the account, what the couple shares (answers, messages, photos, videos, voice messages, memories, letters, drawings, game moves), the latest location of each partner who turned sharing on, call history with a short technical report, asks to talk and planned calls, whether a person shows as busy to their partner, whether a partner has the app open and when they last left it, purchases, usage statistics after the person says yes, reports and blocks, and the problem reports a person sends to the developer. The purpose is to let the two people keep in touch, and the data is used for nothing else.

The database and the application run on a virtual server rented from Gigahost, in one of its own data centres in Sandefjord, Norway. The old server at one.com in Leipzig keeps a copy until it is wiped shortly after the move. Files are in Cloudflare R2 buckets in the EU jurisdiction (`docs/backend/operations.md`, "Hosted deployment"). Clerk handles sign-in and keeps identity data in the USA. PostHog stores usage statistics in Frankfurt. Live drawing and call setup pass through a Cloudflare Worker that stores nothing. Apple delivers pushes. The controller is the only operator.

## Necessity and proportionality

### Shared content

The content is the service, so storing it rests on the agreement with the person. Paeonia is not end-to-end encrypted, because the server reads content to sync it, fill the widgets, build "Download my data" and keep a copy of what someone reports. The cost is that the operator, and anyone who breaks into the server, can read it. The measures under "A breach of intimate content" are what Paeonia does instead.

Retention limits how much there is to read. Content is hidden from both partners when the relationship ends and deleted about 30 days later (`backend/convex/lib/relationshipEnd.ts`, `backend/convex/lib/relationshipCleanup.ts`), notes are deleted after 24 hours (`backend/convex/stories.ts`), and push and retry records after 30 days (`backend/convex/retention.ts`).

### Partner location sharing

Location is the most intrusive part, so it is optional, off until each person turns it on, and rests on consent. `location:update_location_sharing_preference` stores the consent text version with the choice (`backend/convex/location.ts`).

- The server holds one position per person and no history. Each new position overwrites the last (`update_latest_partner_location`). Retry records hold no position either (`backend/convex/location.ts`).
- Sharing is mutual. A person who has not turned it on, or who paused it, does not see the partner (`get_partner_location_visibility`).
- Sharing while the app is closed is a separate switch that is off until the person says yes to its own question (`updates_while_closed`, `offerUpdatesWhileClosed` in `ios/PaeoniaApp/Services/Location/LocationUpdateController.swift`). Turning sharing on does not turn it on.
- The question before sharing starts says that the position is exact, that the partner sees the latest one and how old it is, that days within 1 km are saved without the place, and where to pause or stop (`ios/PaeoniaApp/Features/Location/LocationSharingPrimerView.swift`). Its two buttons look the same, so neither answer is pushed.
- Turning sharing off deletes the stored position at once (`deleteLatestLocationForUser`). It works without a subscription, from the paywall's privacy sheet, because it takes a consent back (`update_location_sharing_preference`).
- The server notes the dates the two were within 1 km of each other, never the place, and deletes each date after 45 days (`backend/convex/lib/together.ts`, `backend/convex/retention.ts`).
- While a person shares, the server asks Apple Weather (WeatherKit) for the weather at their last shared position, rounded to about a kilometre, and keeps only the temperature and the condition, never the place (`backend/convex/memberStatusWeather.ts`, `backend/convex/lib/weatherKit.ts`). It asks only for a recent position (`weatherLookupPosition` in `backend/convex/lib/memberStatus.ts`). Apple gets the rounded position and the server's IP address as its own controller, as with Apple Maps, and nothing that says who the person is. The partner sees the weather only while both share and neither paused, and a pause or turning sharing off deletes it (`partnerStatusFor` in `backend/convex/lib/memberStatus.ts`, `location.ts`). The question before sharing says so, and its text version is `location-sharing-v3`. The weather says roughly what the climate is where someone is, which is far less than the position the partner already sees.

A precise position is more than a distance needs. It is precise because the map is what the person asks for when they turn sharing on. A coarser option would lower the risk and is not built.

### Flirt and other intimate content

Flirt is one topic of questions about attraction. Explicit consent under Art. 9(2)(a) is the only ground that fits, so the app asks the first time a person opens a private topic and stores the yes with the version of the text they saw (`set_private_topics_consent` in `backend/convex/topics.ts`). The server refuses an answer in a private topic without it (`submit_topic_answer`). The switch under Privacy and safety takes the yes back and deletes what the person wrote there, with or without a subscription (`deleteOwnPrivateTopicAnswers` in `backend/convex/lib/privateTopics.ts`). The rest of the paid app works without Flirt, so the consent is freely given.

Elsewhere a person can write about their health, beliefs or love life in a message. Paeonia does not ask for that, does not analyse it, and stores it only to show it to the partner, as the privacy policy says. A consent step before every message would protect nobody.

### 16 and 17 year olds

Paeonia is for people aged 16 and older. Sixteen is the highest age any EEA country sets for consenting to an online service under Art. 8, so a 16 year old can give Paeonia's consents themselves in every country where it is sold. Flirt's questions would not be appropriate for anyone younger.

The sign-in step states that the person is 16 or older and accepts the terms (`ios/PaeoniaApp/Features/Auth/Welcome/WelcomeSignInStep.swift`), the account stores which terms those were (`accepted_terms_version` on `users`), and the App Store rating is 16+. Paeonia checks no ID. A real age check would take an identity document from every user to keep a few people out, which is more data than the risk justifies. An account that belongs to someone younger is deleted when Paeonia learns of it.

A person meets nobody in Paeonia except the one they invited. There are no ads, and usage statistics stay off until the person says yes, as ekomloven § 3-15 requires (`backend/convex/analytics.ts`).

### Calls and safety records

Calls are never recorded. The connection report holds no content and no location, and is deleted after 30 days (`backend/convex/calls.ts`, `backend/convex/retention.ts`). Reports and blocks rest on Paeonia's legitimate interest in a safe service, and are kept three years after a case closes so that a repeated pattern can be seen (`prune_kept_records` in `backend/convex/retention.ts`).

### Problem reports

A person can tell the developer about a bug from the You tab (`backend/convex/problemReports.ts`). This is support, so it rests on the agreement with the person. The report holds what they write, any screenshots they choose, and what the app adds about the phone and the app: versions, phone model, language, region, time zone, a few display and accessibility settings, and whether notifications are allowed. It adds nothing from the relationship. The phone removes place, time and camera details from a screenshot before upload (`CleanPhotoJPEG`).

A screenshot can show the partner's messages or photos, so it can carry the partner's data to the operator. The person chooses each screenshot, and the screen says what else the report holds. Only the operator reads a report, through the admin area, and a screenshot only through a signed link that expires after 15 minutes. A report and its screenshots go a year after the operator closes it, and at once with the account. The person gets them in "Download my data". The partner's data in a screenshot is limited to what the person chose to show the operator, so the risk is low.

## Risks to people and the measures built

| Risk | Harm to the person | Likelihood after the measures | Remaining risk |
| --- | --- | --- | --- |
| Coercive control between partners | Serious | Possible | Medium |
| A breach of intimate content | Severe | Unlikely | Medium |
| A reported partner finds out | Serious | Unlikely | Low |
| IP address exposed in a call | Limited | Unlikely | Low |

### Coercive control between partners

A controlling partner can use a couples app to watch where the other is, when they are online and what they do. Paeonia's own features create this risk, and a 16 or 17 year old with an older partner is the person most exposed to it.

- Nobody can turn location sharing on for their partner. The server takes the person from the session, never from an argument (`backend/convex/location.ts`).
- A person can pause sharing for 1 hour, 4 hours or until morning. The partner is not told. They keep seeing the last position and its age, the same as when a phone has no signal (`paused_until` in `backend/convex/schema.ts`, `get_partner_location_visibility`).
- The partner's local time is hidden while the person does not share their location, because a time zone says roughly where someone is (`get_call_context` in `backend/convex/calls.ts`, the "Their time" Lock Screen widget through `get_lock_screen_state`, the partner's status sheet on the Us tab through `memberStatus:get_partner_status`, all by `shownPartnerTimeZone` in `backend/convex/lib/locationPause.ts`, and `get_letter_delivery_options` and the arrival times of the author's own morning and next-meeting letters in `backend/convex/letters.ts`, which "Download my data" leaves out of those letters altogether). Calls, the widget and the status sheet also hide it during a pause. Letters show it during a pause, because a letter's author must not learn of the pause.
- "Show when I'm here" turns presence off for both partners, including when each was last in the app (`set_shows_presence` in `backend/convex/appPresence.ts`). Changing it either way deletes both stored times, so a person who hides and shows again cannot read when the partner was last in the app while they could not be seen back.
- Either partner can leave, block, or report and leave at any time. The shared space closes for both at once, and a block stops the two from pairing again (`backend/convex/lib/relationshipBlock.ts`, `backend/convex/pairing.ts`).
- An ended relationship comes back only if both say yes, and never after a block or a report (`backend/convex/lib/relationshipRestore.ts`).
- "Download my data" never contains what the partner wrote, uploaded or where they were, so it cannot be used to pull the partner's data out (`backend/convex/lib/dataExportRegistry.ts`).

**What remains.** Paeonia cannot stop a partner from demanding that sharing stays on, or from taking the phone. The pause is built so that using it does not show. The risk stays medium because the harm is serious where it happens and the app cannot see it.

### A breach of intimate content

Messages, photos and Flirt answers could reach other people through a break-in on the server, a leaked link, a processor, a lost phone or a lock screen. Photos that 16 and 17 year olds send each other would be the worst case.

- Access. Every public function takes the person from the session and checks membership, subscription access and blocks before it reads or writes (`backend/convex/lib/auth.ts`, `backend/convex/lib/access.ts`).
- Files. No file has a public address. The app gets a link signed with HMAC-SHA256 that works for 1 to 60 minutes, and the link stops working when the file is removed or the relationship ends (`get_media_signed_url` and `get_media_serve_target` in `backend/convex/media.ts`, `backend/convex/lib/mediaAssetState.ts`).
- Pushes. A push may carry only the fields listed for its kind, and never something a person wrote (`NOTIFICATION_PAYLOAD_FIELDS` in `backend/convex/lib/notifications.ts`). Lock screen detail starts as private (`backend/convex/lib/auth.ts`).
- The operator's tools. The in-app admin area searches accounts, bans and lists open reports with the reporter's note. It never shows relationship content, and it logs each ban (`backend/convex/admin.ts`). The database dashboard is reachable only on the private network (`docs/backend/operations.md`, "Hosted deployment").
- The relay stores nothing, accepts only a 60-second signed ticket from the server, and runs in the EU jurisdiction (`relay/src/index.ts`, `relay/src/room.ts`, `backend/convex/lib/liveTicket.ts`).
- Guessing. Invite code tries are rate limited per person (`backend/convex/lib/rateLimits.ts`), and the server stores a code only as a hash made with a server secret (`hashPairingInviteCode` in `backend/convex/pairing.ts`).
- The phone. Signing out, leaving and account deletion clear the local store, caches, the map's tile cache, widgets and the Spotlight index (`ios/PaeoniaApp/Storage/Privacy/LocalPrivacyPurgeService.swift`). A phone also clears itself when the server says the account was deleted on another phone, but never when a session merely expires (`AccountDeletedSignal` in `ios/PaeoniaApp/Services/Auth/AuthService.swift`). That signal reaches a phone at launch, or within the 15 minutes its last token is valid. A phone that stays closed longer keeps the data until someone signs in on it, which clears it. The Spotlight index also empties when the couple loses access (`ios/PaeoniaApp/Features/Siri/Foundation/SiriEntityIndexer.swift`). The chats given to Spotlight and Siri leave private topics out (`ios/PaeoniaApp/Features/Siri/Messages/SiriChats.swift`). An optional app lock asks for Face ID, and while it is on, notifications are not given to Siri as messages (`ios/PaeoniaApp/Features/AppLock/`, `ios/PaeoniaNotificationService/NotificationService.swift`). Files use iOS's default protection, readable after the first unlock, because the widgets, the notification extension and location updates read them while the phone is locked. iOS lists calls in the Phone app's Recents, as for any calling app.
- The server. A firewall lets only Cloudflare reach the web server and keeps every other port off the internet, and SSH listens on the private network only. The watchdog emails the controller on an SSH login from outside the private network, a change to SSH keys, sudo rules, login accounts or secret files, a new public port, and a database export nobody announced. The database files, keys and credentials on the server are readable by root only. The offsite backups are encrypted with a key of Paeonia's before upload, and the key is kept on the server and on the controller's Mac, in a folder that iCloud Drive syncs (`/srv/backup/README.md` on the server, `docs/backend/operations.md` under "Hosted deployment"). A T3 Code server on the same machine is a second way in: the controller reaches it through a Cloudflare tunnel, and it runs commands as the server's administrator. T3 Code controls who reaches it, not the private network.
- Retention. Content goes about 30 days after a relationship ends, and location, the battery and weather, hearts, nicknames and call reports go at once (`endRelationshipForPair` in `backend/convex/lib/relationshipEnd.ts`). Account deletion removes the profile, devices and location in one step and the identity at Clerk after it (`backend/convex/accountDeletion.ts`). It no longer waits for PostHog, whose delete is retried on its own and emails the operator when it keeps failing (`backend/convex/lib/analyticsDeletions.ts`). Self-hosted Convex leaves a deleted file in R2, so the nightly backup removes files and search index pieces that no database row has named for about 2 days (`/srv/backup/prune-r2-orphans.py`). Copies of the database made for a runtime upgrade go after 14 days, and server logs after 30. After a restore from a backup, accounts deleted since the backup are deleted again (`reconcile_deleted_clerk_users` in `backend/convex/accountDeletion.ts`).

**What remains.** The content is readable on the server, one person has full access, and the database is on one rented server. The server's disk is not encrypted inside the virtual machine. Encrypting it there would not keep the host out, because the key would sit in the same machine's memory, so physical security rests on Gigahost's processing agreement and on the data centre Gigahost runs itself. Until the old server in Leipzig is wiped, one.com's processing agreement covers its copy, and its Schedule 2 lists one.com's security measures. Development backends on the controller's Mac hold no rows or files from the hosted deployment, only made-up test accounts and the question catalog, and they make their own secrets except the live relay's (`scripts/local-backend`). The copies an earlier version made were deleted on 9 December 2026, and a development backend from that version is deleted on its next start.

### A reported partner finds out

A person who reports a partner may be at risk if the partner learns of it.

- A report ends the relationship, and the partner's records read as an ordinary leave. Only the server and the reporter's own records hold the real reason (`REASON_FOR_PARTNER` in `backend/convex/lib/relationshipEnd.ts`).
- The safety warning on a later invite shows only to the person who reported (`hasSafetyWarningFor` in `backend/convex/pairing.ts`).
- The reported person's data download leaves out the report, the snapshot, the operator's notes, the safety flag and the reason the relationship ended (`backend/convex/lib/dataExportRegistry.ts`).
- The push about a new report goes to the operator only and says nothing but that a case is open (`alertAdminsOfNewCase` in `backend/convex/lib/adminAlerts.ts`).
- The snapshot of reported content is deleted 180 days after the first action on it (`backend/convex/moderation.ts`).

**What remains.** The partner can guess from the timing, and they see it when the operator removes their content or closes their account. A manual answer to an access request from the reported person must leave the report out, as Art. 15(4) allows.

### IP address exposed in a call

Calls connect directly between the two phones where the network allows it, so each phone gets the other's IP address. An address shows roughly which town a phone is in.

- While a person has paused location sharing, their calls go only through Cloudflare's relay, and the partner's phone never gets their address. If the relay is unavailable the call is refused, not sent directly (`ice_server_access` and `get_call_ice_servers` in `backend/convex/calls.ts`).
- A ringing phone sends its own address only after its person answers (`docs/features/calling.md`).
- Relay credentials are made per call and revoked when it ends (`revoke_turn_credentials`).
- Only the two members of an active couple can call each other, so a former or blocked partner cannot (`start_call` in `backend/convex/calls.ts`).
- The privacy policy says all of this under "Calls".

**What remains.** A person who never turned location sharing on, or turned it off, gives their partner's phone their address in every call. The controller accepted this on 15 November 2026, because sending every call through the relay would cost more than the risk warrants. Reading the address takes technical skill, and it shows a town, not a street.

## Conclusion

With the measures above, no risk stays high. Two stay medium. Control between partners is one, which no app can rule out. A breach is the other, where the harm would be severe and the likelihood is low. Prior consultation with Datatilsynet under Art. 36 is not needed. Its one condition, that development copies of the data end (under "A breach of intimate content"), was met on 9 December 2026.

Review this assessment once a year, and before any change that stores location history, lets people outside the couple see content, lowers the age limit, or adds a processor.

Signed by the controller:

Name: Hjalmar Karlsen

Date: 11 December 2026

Signature: on the signed PDF of version 7, which the controller keeps with the signed PostHog agreement outside the repository.

## To confirm or sign outside the repository

- **Data processing agreements.** PostHog's was signed on 17 October 2026, and the controller keeps the signed copy. Gigahost's was accepted in Gigahost's portal on 10 December 2026, and the controller keeps the signed copy. Gigahost uses no sub-processors and must give notice before it adds one (clause 6), moves no data out of the EEA without an instruction or a lawful basis (clause 9), and deletes the data after the customer has exported it when the contract ends (clause 11). Clerk's and Cloudflare's apply automatically with their service terms. one.com's agreement (dated 17 June 2025, one.com/en/legal/dpa) applies automatically with its terms and covers the old VPS in Leipzig until its copy is wiped, with dogado GmbH and Envia TEL GmbH in Germany as sub-processors. It speaks of customers in the EU, and one.com confirmed by email on 1 December 2026 that it applies to all customers, this Norwegian order included. The controller keeps that email with the signed PostHog agreement. The mail for contact@paeonia.no and support@paeonia.no goes to iCloud Mail, and Apple offers no processing agreement for iCloud+. The controller accepts that for a one-person support inbox and moves the two addresses to a provider with an agreement if support grows.
- **Transfers to the USA.** Clerk, Inc., PostHog Inc and Cloudflare, Inc. are active on the EU-US Data Privacy Framework list (checked 18 November 2026). Apple Inc. gets the weather lookups from Paeonia's server: a position rounded to about a kilometre with nothing that names the person, under the Apple Developer Program License Agreement. Paeonia treats this as a transfer of pseudonymous data with low risk. Apple's own Data Privacy Framework entry was not confirmed on 25 November 2026. Check it, and these, at each yearly review.
- **A new version.** Sign it as a PDF, the way the earlier versions were signed.
- **App Store Connect privacy answers.** They must match the privacy manifests (`ios/PaeoniaApp/Resources/PrivacyInfo.xcprivacy`) and the record of processing.
- **Age rating.** Answer the questionnaire so that the rating is 16+.
- **EU trader status.** A private person who sells a paid app is most likely a trader under the Digital Services Act. Apple then publishes the trader's address and phone number on the App Store page, and asks for both to be verified.
- **Accounting law.** Apple is the seller of every purchase, so Paeonia's per-person purchase rows are not bookkeeping records. They are kept three years after the purchase year to answer a claim (foreldelsesloven § 2). The controller's own books rest on Apple's payout reports, which are kept outside the app for as long as bokføringsloven requires.
- **The backup key on the Mac.** It sits in a folder that iCloud Drive syncs. Turn on Advanced Data Protection for the controller's Apple Account, so Apple cannot read it.
