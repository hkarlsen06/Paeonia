# Accessibility release gate

No label is verified, and this development audit is not legal certification. The App Store answers and the public statement are prepared, not published.

## Criteria and scope

Apple requires every common task to work with a feature before an app claims its label, separately for each supported device. That includes first launch, third-party sign-in, purchases, settings, widgets and notification actions. Use the current [overview and evaluation criteria](https://developer.apple.com/help/app-store-connect/manage-app-accessibility/overview-of-accessibility-nutrition-labels).

You > Accessibility has switches for extra controls, descriptions and transcripts, and high contrast. Extra controls also turn on with SwiftUI's [`accessibilityEnabled`](https://developer.apple.com/documentation/swiftui/environmentvalues/accessibilityenabled), and descriptions with [VoiceOver](https://developer.apple.com/documentation/swiftui/environmentvalues/accessibilityvoiceoverenabled), before sign-in too. XCTest and `agent-device` set the first but not VoiceOver. Hiding optional controls keeps drafts, stored descriptions, validation and failed-save recovery. The settings journey passed at Large and AX5, and both drawing games passed description-read recovery at both sizes. Debug scenarios simulate only Paeonia's presentation input, so they do not validate real assistive technology.

Our goals go beyond Apple's labels: comfortable AX5 layouts, 44-point custom targets, efficient navigation, stable focus, accessible creation, durable drafts and correction after sharing.

## Task matrix

`S` means source inspected, `J` a simulator journey without assistive technology, `A` a completed automated audit, `U` a passing automated journey, `R` passing assertions recovered from the incomplete AX5 run, and `P` runtime verification still to do. `U` and `R` cover only the named assertions, never a whole workflow. Every row is still pending for real assistive technology and for iPad. The scenario for each task is in `ios/PaeoniaApp/App/DeveloperScenarios/DeveloperScenario+App.swift`.

For each row, cover ready, empty, loading, offline, failure, disabled, completed and interrupted states, and record any state that does not apply with a reason. Check English and Norwegian Bokmål, long names, AX5, Bold Text, Reduce Motion, Increase Contrast with Reduce Transparency, and grayscale. Check focus after presentation, error, live update and dismissal. Locked answers, secret targets, unfinished creature parts and private nickname sources must never reach speech, braille, the tree or announcements.

| Task | iPhone | iPad | Particular state or privacy checks |
| --- | --- | --- | --- |
| First launch and invitation paste | S/A/P | S/P | Saved progress, invalid invite, interruption, optional welcome doodle. |
| Apple and Google authentication | S/A/P | S/P | Actual provider sheets, dictation, cancellation, failure, restored session. Local fixtures cannot verify providers. |
| Profile and mandatory photo | S/U/P | S/P | Large and AX5 Photos/Zoom/Apply and profile editing/cancellation passed selected assertions. Actual authentication, denial/retry and AT focus remain pending. |
| First shared activities | S/U/P | S/P | Date, first drawing and answer, joiner's unwrap, consent, notification refusal, restart. |
| Pair and invite | S/P | S/P | Copy/share code, invalid or expired code, safety warning, joining, partner joins live. |
| Subscription and access changes | S/A/P | S/P | Loading price, trial, choose plan, actual StoreKit sheet, pending/cancel/failure, restore, lost access. |
| Streak restore | S/P | S/P | Eligibility, expired offer, actual purchase, restored state. |
| Home and hearts | S/A/P | S/P | Cached content, loading order, partner activity, heart feedback without motion or sound, no repeated announcements. |
| Daily question and waiting | S/A/U/P | S/P | Neither, one, both answered, waiting, day ended, skipped, queued/failed send. |
| Answer creation | S/A/U/P | S/P | Text, either/or, partner choice, photo, voice; draft survival, keyboard, mic/photos denial, disabled Send. |
| Mutual reveal and history | S/U/P | S/P | Hidden answer absent from semantic output until own answer; stable focus when partner answers. |
| Topics and Flirt | S/P | S/P | Pick question, private topic exclusions, waiting/reveal, completion, history. No new question content in this work. |
| Chat text and thread navigation | S/U/P | S/P | Text, pagination, unread, quote/reply, timestamp, edit/delete, reactions, favorites, removed targets. |
| Chat photos | S/P | S/P | Multiple photos, caption, author/edit/read descriptions, retry, gallery, save, privacy. |
| Chat and daily voice | S/P | S/P | Start/stop without hold, transcript author/edit/read, playback/seek/retry, unavailable audio, interruption. |
| Memories | S/A/U/P | S/P | Title/date, notes, photos/descriptions, place, save/delete, comments, long content. |
| Memories map | S/P | S/P | Textual place/list alternatives, clusters, countries/cities, selection, detail destination. |
| Stories and archive | S/U/R/P | S/P | Camera/library, caption/description, posting, pause, next/previous, expiry, archive, reply/reaction/delete/share. |
| Story notes | S/P | S/P | Own/partner note, edit, expiry, interruption, reactions. |
| Shared drawing | S/J/A/U/P | S/P | Large and AX5 native creation, description, undo and history correction passed assertions; frame warnings remain. Tools, color indicators, clear/undo, draft/send and live edits need full AT journeys. |
| Countdowns and milestones | S/P | S/P | Calendar, birthdays, long title, past/future/today, edit/delete, spoken full date and duration. |
| Location and Home map | S/P | S/P | Sharing off, primer/denial, finding/no fix, partner off, pause/resume, last-known/stale, textual places, pan/zoom/reset. |
| Search, favorites and look-back | S/P | S/P | No results, local/offline result, deleted target, star/unstar, opening the right content. |
| Games setup and hub | S/P | S/P | Invite, first instructions, partner here/away, turn/wait/reveal, records/history/favorite/share/chat. |
| Ludo | S/U/P | S/P | Inspect both players' pawns, home/track/finish, roll without drag, legal destination/capture, disabled move, win. |
| Four in a Row | S/U/P | S/P | Every row and column owner, full column, selection/drop, opponent turn, win/draw. |
| Dots and Boxes | S/U/P | S/P | Large and AX5 native side/closure/disabled-side/extra-turn assertions passed. Inspect ownership, turn changes and outcome with AT. |
| Ultimate Tic-Tac-Toe | S/U/P | S/P | Nine boards and 81 cells, legal board, selected square, lock in, won/drawn subboard, result. |
| Consensio | S/U/R/P | S/P | Scale endpoints, set/adjust position without dragging, hidden target excluded, revealed owners and positions. |
| Guess my spot | S/P | S/P | Photo clue, author place, guess arbitrary place, map controls, reveal/distance. Never initialize from secret coordinates or photo metadata. |
| Draw & Guess | S/U/P | S/P | Choose word privately, create clue accessibly, guess without sight, letters/hints, scoring/timing, replay without long press. |
| Odd Creatures | S/U/P | S/P | Native shape creation, only allowed previous strip, hidden parts, reveal, geometry readouts, share. Freehand meaning is not described. |
| Mind Meld | S/P | S/P | Dictation/editing, face-down word privacy, waiting, reveal focus, restart, history, long words. |
| Piccante | P | P | Not yet reviewed. Added after this audit. |
| Story Chain | S/P | S/P | Read author and line, write/dictate/edit, word dare, live typing focus, name and finish, history. |
| Settings and permissions | S/A/U/P | S/P | Profile, private nickname, decorations, board marks, dates, notifications and location; disabled and denied controls explain recovery. |
| App lock | S/P | S/P | Unlock/cancel/failure, passcode fallback, background privacy shield, deferred link, changed OS security. |
| Privacy and reporting | S/A/P | S/P | Consent, correction, reporting, loading/status/failure; report remains private. |
| Export | S/P | S/P | Request/preparing/ready, download/share, expiry, retry; alternatives preserved in exported content. |
| Leave, delete and sign out | S/P | S/P | Explicit confirmation, cancel, failed request, access change, local privacy purge; focus lands usefully. |
| Home Screen widgets | S/P | S/P | Placeholder, locked/redacted, cached/stale, tinted/contrast variants, semantic text and correct link. |
| Lock Screen widgets | S/P | S/P | Small text constraints, symbols, privacy and dates, link destination. |
| Notification actions | S/P | S/P | Reply/heart, locked phone, queued offline, failure, accessible system text field, no private lock-screen leak. |
| Deep links | S/P | S/P | Drawing, daily/chat, game chat, topics, memories/comments, stories/replies, Us/dates/games/streak/subscription/export; signed out, locked, removed or unavailable. |

## November 2026 checks

These ran on simulators without assistive technology, so they close no `P` cell. `AccessibilityReleaseChecksUITests` repeats the touch target, paste, location, keyboard and microphone checks. Run it with `XCODE_TEST_AGENT_KEEP_ARTIFACTS=1 ./scripts/xcode-test-agent.sh --ui -- -only-testing:PaeoniaAppUITests/AccessibilityReleaseChecksUITests`.

- **Small screens.** The Duo folded closed (466 by 678 points) is the pool's shortest screen, close to the iPhone SE's 667-point height. Welcome, sign-in, code entry, invite, paywall, Us, Chats, the daily answer, the drawing widget, the memory editor, You and Games fit at Large in Norwegian and reflow at AX5. The pool has no 375-point-wide iPhone, so that width is unchecked.
- **Contrast.** Every text token passes 4.5:1 on every plum surface, except `accent` on `plumPressed` at 4.48:1, which no text uses. `pink`, `petalWarm`, `petalPressed` and `coralBright` fall to 3.3 to 3.9:1 on raised surfaces and appear there only as glyphs, tints and pressed fills, where 3:1 applies. Apple's audit flagged 28 texts at Large. `swift scripts/accessibility-contrast.swift <screenshot> <x> <y> <width> <height>` measured them at 5.2:1 to 16.5:1, except a disabled Send at 2.8:1, which WCAG exempts. Control borders (1.17:1) are decorative, because fields also differ by fill, and Increase Contrast raises them.
- **Touch targets.** The system paste button, sliders, switches, the compact date picker, navigation bar buttons and the links inside the sign-in sentence keep their system sizes. A `UIColorWell` takes taps only inside its own small frame, so the custom color is a cell that opens the system picker.
- **Sheets and keyboards.** Every sheet that blocks swipe-to-dismiss has Cancel, Not now or two answers, or blocks only while it saves. A vertical `TextField` never calls `onSubmit`, so `PaeoniaMultilineTextField(onReturn:)` handles Return. The shared iPhones have a hardware keyboard connected, so there the test checks focus and Return only.

## Label recommendations, not submitted

| Apple label | iPhone | iPad | Remaining gate |
| --- | --- | --- | --- |
| [VoiceOver](https://developer.apple.com/help/app-store-connect/manage-app-accessibility/voiceover-evaluation-criteria) | blocked | blocked | Blind drawing participation and competitive fairness are unresolved. Needs proficient end-to-end device testing for order, headings, focus, actions, announcements and privacy across the matrix. |
| [Voice Control](https://developer.apple.com/help/app-store-connect/manage-app-accessibility/voice-control-evaluation-criteria) | unverified | unverified | Name and number overlays, dictation and editing, scrolling, secondary actions, boards and maps, and real provider and purchase sheets by voice alone. |
| [Larger Text](https://developer.apple.com/help/app-store-connect/manage-app-accessibility/larger-text-evaluation-criteria) | unverified | unverified | At least 200% or the system maximum. Home and Questions findings, the full matrix, small screens and iPad resizing are open. |
| [Dark Interface](https://developer.apple.com/help/app-store-connect/manage-app-accessibility/dark-interface-evaluation-criteria) | unverified | unverified | The plum theme is dark. Check launch, transitions, keyboard, crop, provider and purchase sheets for flashes. |
| [Differentiate Without Color Alone](https://developer.apple.com/help/app-store-connect/manage-app-accessibility/differentiate-without-color-alone-evaluation-criteria) | unverified | unverified | Grayscale check of partners, turns, selected tools, errors and completion on both devices. |
| [Sufficient Contrast](https://developer.apple.com/help/app-store-connect/manage-app-accessibility/sufficient-contrast-evaluation-criteria) | unverified | unverified | Large-size findings measured 5.2:1 or more. AX5 and Norwegian findings are open. Measure every relevant rendered state. |
| [Reduced Motion](https://developer.apple.com/help/app-store-connect/manage-app-accessibility/reduced-motion-evaluation-criteria) | unverified | unverified | Launch, live changes, every game and effect, interruptions, flashing, and sound or haptic alternatives. The last Reduce Motion group did not run because Settings could not open Motion. |
| [Captions](https://developer.apple.com/help/app-store-connect/manage-app-accessibility/captions-evaluation-criteria) | unverified | unverified | Audio transcripts can qualify. Accuracy, availability, discoverability and complete voice journeys are unverified. No video claim. |
| [Audio Descriptions](https://developer.apple.com/help/app-store-connect/manage-app-accessibility/audio-descriptions-evaluation-criteria) | inapplicable | inapplicable | No time-based video narrative. Re-evaluate if such media is added. |

Recommended App Store Connect answers today: support none of the nine labels on either device. Select a label only after its gate closes. The English and Norwegian public statement is prepared with `support@paeonia.no` and known limitations, and is not published. Link `https://paeonia.no/accessibility/` only once that page is deployed.

## Release gate

- [ ] Verify with real VoiceOver, Voice Control and Switch Control, before launch and during open editors. Verify the settings route with Full Keyboard Access, and that hiding fields keeps authored content.
- [ ] Re-verify later source changes and the affected actual-size UI groups. Record the commit, build, device, OS, language, size and preferences.
- [ ] Run cohorts with `XCODE_TEST_AGENT_KEEP_ARTIFACTS=1 ./scripts/xcode-test-agent.sh [--ui] -- -collect-test-diagnostics never`, split so each finishes within 600 seconds. A stalled wrapper is not a pass.
- [ ] Resolve or substantiate every audit finding and runtime frame warning. An unavailable element is unresolved, not a false positive.
- [ ] Complete every matrix task on iPhone and iPad with proficient VoiceOver, including private content in speech, braille, the tree and notifications.
- [ ] Complete the matrix with Voice Control alone, including real Apple and Google sign-in and sandbox purchase, cancellation, pending purchase, restore and access changes.
- [ ] Test creation, navigation, media and boards with Switch Control and Full Keyboard Access. No focus traps, overlap or stuck keyboards.
- [ ] Review 200% text and AX5 in both languages, Bold Text, long content, small iPhone and iPad portrait, landscape and narrow windows.
- [ ] Measure text, symbols and controls across opacity, gradients, images, placeholders and selected, pressed, disabled and error states, with grayscale and Increase Contrast with Reduce Transparency together.
- [ ] Test Reduce Motion before launch and during animation. No hazardous flashing, and results never depend on animation callbacks.
- [ ] Verify authored media alternatives through creation, editing, interrupted upload, sharing, display, export and deletion. Do not send intimate media externally without explicit consent.
- [ ] Reconcile the public statement and App Store answers with the final tested build, and publish only through the normal release process.

For actual-size cohorts, take the simulator lock, set Large or `accessibility-extra-extra-extra-large` with the Device panel, close the panel before the wrapper, and leave `XCODE_TEST_AGENT_DESTINATION` unset. The wrapper puts the simulator back to Large when the run ends. Physical assistive-technology checks need an authorized device session.

## Usability protocol, pending

Recruit regular VoiceOver and Voice Control users, and people who use large text, Switch Control or keyboard access, on iPhone and iPad in both languages. Agree compensation, recording consent and an accessible way to stop. Use synthetic couple content. Give tasks without naming controls or gestures: start or join a space, answer and reveal, exchange described photos and transcribed voice, draw, play every game, inspect a shared place, change privacy, export and leave. Include going offline, failed sending, refused permissions, real sign-in and a sandbox purchase cancelled and restored without a charge. Record independent completion, help needed, focus loss, missed state, wrong actions, hidden information, fatigue and recovery. Speed is not the main measure. This stays pending until those sessions and their repeats happen.
