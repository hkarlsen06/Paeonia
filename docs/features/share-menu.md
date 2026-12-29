# Paeonia in iOS's share menu

A person shares photos, videos, a link or a text from another app, picks Paeonia in iOS's share menu and chooses where it goes. The list has the places and the words of the camera's "Send til" (`CameraSendSheet`). `ios/PaeoniaShare/` is the extension, `ios/PaeoniaShareShared/` is what it shares with the app, and `Features/ShareMenu/` in the app takes in what was handed over.

## Where it goes

- "Bare oss" is an ordinary message that stays, unlike the camera's, because people often want to go back to what they share from Photos and Safari. `CameraSender.sharesViewOnce` is the one switch.
- Nothing is ticked at first. The button then says "Send til Bare oss" and sends there with one tap.
- A message holds four photos and videos, so more become several messages, in the order the other app hands them over (Photos uses the library's order, not the order they were picked). Each one becomes a story of its own, and all of them become one memory.
- A link or a text goes only to chats. The title comes from the other app. The share menu never fetches the page, its title or its picture.
- A Live Photo goes as its photo, and a GIF still moves in a chat.
- At most 20 go at a time (`SharedContent.mostMedia`). iOS lists Paeonia for more than that, so the person is told why instead of not finding it.

## The way to the partner

1. The extension seals the parcel in the app group (`ParcelWriter`). A video is made small there, because iOS stops the video encoder while the app is in the background.
2. iOS starts Paeonia in the background (`ShareWake`), and `ShareInbox` moves the parcel to the ordinary outbox. The app also looks for parcels when it opens, at a push, at a background refresh and after an upload.
3. The outbox sends it, like everything else.

iOS starts Paeonia only when a background download from the extension is done and the extension's process is gone. So the extension ends its process a second after the menu closes, and there are several downloads, each later than the one before. With Background App Refresh off iOS starts nothing, and in Low Power Mode it may not. Then the screen says "Det sendes når du åpner Paeonia" instead of "Sendes av seg selv", as it does when an earlier parcel has waited for more than a minute. It never says that something is sent.

## When something goes wrong

- Only opening a parcel can give anything up (`OpenedParcel.canNeverBeRead`): a broken seal, a missing file, or a file iOS can't open. The files beside it still go. If the sealed list of places is broken, nothing goes.
- Every other failure, such as a full phone, keeps the whole parcel, and the next chance tries again. It is given up when it has failed on seven different days. A day on which it only waits for the subscription, the sign-in or the couple's keys has no try, so it doesn't count.
- Each try is noted before it starts (`ShareTry`), and the note goes when the try ends, when the app leaves the screen or when iOS says its time is up. If a note is still there the next time, the app closed in the middle, and the parcel waits until the app has been on the screen for ten seconds. After three times on the screen it is given up, so a parcel that makes the app crash can't keep Paeonia from opening. iOS also closes apps in the background for reasons of its own, so that only holds a parcel back.
- When something is given up, a banner in the app says "Noe du delte, ble ikke sendt. Del det på nytt." It stays until it is dismissed. The parcel can't be opened, so nothing in a chat could show it.

## The keys

- The couple's keys never leave the app, and the extension can't reach them. The app makes a key pair for the share menu alone (`ShareKey`). The extension gets the public half, so it can close a parcel and never open one.
- Every person and couple on a phone has a key pair of their own, called a door. A parcel from another door is deleted unread.
- The sealed manifest says where the parcel goes. Every file is bound to the manifest, the parcel and its place in it, so a file that is changed, cut, swapped or moved to another parcel can't be opened.
- Everything in a parcel goes into the outbox in one save, or nothing does, and it is noted as taken right after. Every write gets its id from the parcel's id. The app looks for those ids in the outbox before it takes a parcel in, and the server takes a write with the same id once. The ids of stories, memories and files are new each time, so a second write is refused and never becomes a second story.

## What lies on the phone

| What | Where | Until |
|---|---|---|
| The sealed parcel, and how the tries went | `ShareMenu/` in the app group, never in a backup | the outbox has it, or the person signs out or leaves the couple |
| The public key and the titles of the three questions in the list | the keychain, only while the phone is unlocked | sign-out, a breakup or a lapsed subscription |
| A copy that iOS makes of a photo or video it can't open where it lies, readable | the share menu's own temporary folder, which only the share menu reaches | iOS has read it. If iOS closes the menu in the middle, the next time the menu opens ten minutes later or more |
| The key that opens parcels | the app's own keychain group, from the first unlock after a restart | sign-out or a breakup |

A lapsed subscription closes the share menu, and what already waits stays. If the subscription is back within a day it is sent. After that a message says "Ikke sendt", as in the chat.

With App Lock on, the share menu asks for Face ID or the passcode every time, before it shows or reads anything, also whether there is a couple. While the other app isn't in front it covers itself, for the picture in the app switcher. When the other app has been in the background it is locked again and asks on return, whatever time is chosen in the app. What is being sealed goes on.

Nothing here may need the phone's database until there is a parcel to take in. A push after a restart comes before the phone is unlocked, and opening the database then stops the app (`PaeoniaLocalStore.shared`).
