# Screens in code

The developer names screens the way users see them. Code names often differ. This file maps a user's name to the code entry point. From there, read the code: it is the source of truth for what a screen does. Paths are under `ios/PaeoniaApp/` unless they say otherwise.

## Tabs

`MainTab` (`App/MainTab.swift`) lists the tabs, and `App/MainTabView+Tabs.swift` builds each one.

| Users say (nb) | `MainTab` | Root view | Folder |
|---|---|---|---|
| Us (Oss) | `us` | `PairedHomeView` | `Features/Pairing/Home/` |
| Chats (Chatter) | `questions` | `DailyChallengeScreen` in `DailyChallengeView.swift` | `Features/DailyChallenge/Challenge/` |
| Camera (Kamera) | `camera` | `CameraTabView` | `Features/Camera/`, with the camera and its editor in `Features/Stories/Composer/` |
| Games (Spill) | `games` | `GamesRootView`, `GamesHubView` | `Features/Games/Hub/` |
| Memories (Minner) | `memories` | `MemoriesScreen` | `Features/Memories/Timeline/` |

You (Deg) is a page pushed on Us from the button under your own picture (`YouPage`). Its screen is `SettingsView` in `Features/Settings/`. Analytics and the place sent to the partner's phone call it `settings`.

Code and comments call the Us screen Home. Deep links, badges, analytics and live-feed topics name the tab `us`. The screen's own views and element IDs keep `home`.

## Us

- Today's question: `Features/DailyPrompt/`. Answering opens `Features/DailyChallenge/AnswerFlow/`. After that the note (`DailyPromptNote`) takes the picture's place. Once both have answered, it shows `DailyQuestionExchange` until the next question, or until the person hides it on that phone, and a tap opens the question's chat over Us (`App/MainTabView+UsChat.swift`).
- Drawing tile and the drawing screen: `Features/WidgetDrawing/`.
- Map card and hearts: `Features/Location/Map/`, `Features/Hearts/`. "Ask for location" (Be om posisjon), there and in Just us: `Features/Location/Ask/`. The partner's battery, weather and local time sheet: `Features/PartnerStatus/`.
- Stories row, viewer and archive: `Features/Stories/`.
- Mail (Post) card and letters: `Features/Mail/`. The page that hides a letter for the first evening apart: `Features/Mail/Hide/`, offered by the visit card's row in `Features/Countdown/Visits/Goodbye/`.
- Countdown tile and the Milestones sheet: `Features/Countdown/`, with visits in `Visits/` and countdowns and birthdays in `CoupleDates/`. The flower that opens toward the date: `Features/Flower/CountdownFlower.swift`.
- Look-back card: `Features/LookBack/`. Anniversary recap: `Features/Recap/`.
- Things to try (Ting å prøve): `Features/Pairing/Home/FirstSteps/`.
- Streak badge, milestone and restore: `Features/StreakRestore/`.
- The partner's floating avatar while both have the app open: `Features/Presence/`, run from `App/MainTabView+Presence.swift`.
- Calls, "Want to talk?" and Together during a call: `Features/Calls/`.
- Search: `Features/Search/`. `Engine/` ranks the matches (the `PaeoniaSearch` module), and `scripts/search-benchmark` scores it. `Services/History/` reads the older history and recognises what is in photos, and keeps both on the phone.

## Chats

- Just us (Bare oss), the couple chat: `CoupleChatCard`. Every chat, whatever it is about, is one page: `Features/Chat/` (`ThreadChatView`).
- Topics (Temaer): `Features/Topics/`.
- Game chats: `Features/Chat/Game/`.

## Games

Each game has a design doc in `docs/games/`. Where the user's name differs from the code name:

| Users say (nb) | Code |
|---|---|
| Odd Creatures (Rare skapninger), history "Our creatures" | `Features/Games/ExquisiteCorpse/` |
| Four in a Row (Fire på rad) | `Features/Games/BoardGames/ConnectFour/` |
| Mind Meld (Tenk likt) | `Features/Games/MindMeld/` |
| Story Chain (Skrivestafett), history "Our stories" | `Features/Games/StoryChain/` |
| Draw & Guess (Tegn og gjett), history "Our drawings" | `Features/Games/DrawAndGuess/` |
| Guess my spot (Gjett hvor) | `Features/Games/GuessMySpot/` |

The rest (Consensio, Piccante, Dots and Boxes, Ultimate Tic-Tac-Toe, Ludo) use their own names. The first-time steps and game settings are in `Features/Games/Setup/`.

## Memories

- A memory's page: `Features/Memories/Detail/`.
- A new memory in three steps is `NewMemoryEditor`, the page after the camera button is `CameraMemoryEditor`, and changing a memory is `MemoryEditorView`, all in `Features/Memories/Editor/`.
- Our places (Stedene våre): `Features/Memories/Map/`.

## You

Profile, partner nickname, notifications, location, sounds, accessibility, subscription and licences each have a folder in `Features/Settings/`. Elsewhere:

- Encryption & devices (Kryptering og enheter), including requests and recovery, lives in `Features/Encryption/`. The setup and code checks before the tabs use the same screens.
- App lock: `Features/AppLock/`.
- Privacy and safety, including "Download my data": `Features/PrivacySafety/`.
- Report a problem: `Features/Settings/ProblemReports/`. The developer answers in Admin (`Features/Admin/Cases/`).
- Copy support code: `Shared/Components/SupportCodeButton.swift`. It copies the account ID, which Admin search takes. Screens outside the paired app have it too: the paywall, the invite screen, the encryption recovery and unavailable screens, the closed account, and the screen shown when the app can't open its data.
- Admin: `Features/Admin/`.

## Before the tabs

`App/RootView+Screens.swift` maps each `AppState` to its screen.

- Welcome and sign-in: `Features/Auth/Welcome/`. Profile setup: `Features/Auth/Onboarding/`.
- The steps before the paywall: `Features/Onboarding/Inviter/Setup/`. Paywall: `Features/Paywall/`.
- The mark's arrival over the paywall right after those steps: `Features/Paywall/Arrival/`, timed in `PaywallArrivalScore.swift`.
- Invite screen: `Features/Pairing/Invite/`. Join screen: `Features/Pairing/Join/`.
- The letter written while the invitation is out, with the screen that gives it and its card on Us: `Features/Pairing/WaitingLetter/` ([decisions](../features/waiting-letter.md)).
- Pairing celebration: `Features/Pairing/Celebration/`. The joiner's first day: `Features/Onboarding/PostPairing/`. The flower both get after their first shared answer: `FirstDayEndingView` there, and `Features/Flower/FirstFlowerView.swift`.

## Outside the app

- Lock Screen and Home Screen widgets: `ios/PaeoniaWidget/`, sharing models with the app through `ios/PaeoniaShared/`. The flower widget shows pictures that `scripts/render-flower-pictures` draws from the app's flower.
- Siri, Shortcuts and Spotlight: `Features/Siri/`. "Call my partner" through Siri: `ios/PaeoniaSiriCalls/`.
- Paeonia in iOS's share menu: `ios/PaeoniaShare/`, and `Features/ShareMenu/` in the app ([decisions](../features/share-menu.md)).
