# Ideas for the next update

Ideas the developer wants to pick up after 1.1. Nothing here is approved to build until the developer says so. Settle any open questions first, then move the result to `docs/features/`.

The update after 1.1 is 1.2.0. Its fixes come first and land on `main`, and the central camera is planned for the same version. Apple approved 1.1 (build 20261227.2211, `bc35f52f5`) on 28 December 2026, so `main` carries the number 1.2.0. The list of fixes is on the developer's Mac, at the top of `~/repo/paeonia-sprint/keep/astra-review-1.1.md`.

## A central camera

Discussed on 27 December 2026. Take the picture first and choose where it goes afterwards, as in Snapchat, from one camera that is always easy to reach.

### The problem

It is easy to give up on a picture. You have to work out where to send it, and you forget that the couple's chat and stories exist. Snapchat avoids this because every place to send to is listed each time. So the list has two jobs, choosing and reminding.

### Decided

- **A "Send til" list** opens after the picture, a much shorter version of Snapchat's. The person can tick several rows.
  1. "Bare oss", view once.
  2. Your story, 24 hours.
  3. Minner, kept.
  4. Recent question chats, in their own group below.
- **Nothing is ticked when the list opens**, not even the last choice. A wrong tick could send a story as view once.
- **Ticking Minner expands its row** with a title field, already filled in with the date or something similar. A memory needs a title today, and this keeps it quick.
- **"Bare oss" and Minner can be ticked together.** The line under "Bare oss" then changes from "Vises én gang" to "Ligger også i Minner", so nobody believes the picture disappears.
- **Saving to memories is a small icon beside "Send til"**, on the screen right after the picture.
- **The icon is the memories icon, and it saves at once** with the date as the title. The person can change the title later.
- **The camera is a tab in the middle**: Oss, Chatter, Kamera, Spill, Minner. The developer chose it because people know it from other apps. It is a real tab: the live picture fills the whole screen like the other cameras in the app, the tab bar floats on it, there is no close button, and the person leaves by tapping another tab. The developer turned down a camera that opens over the current tab, and one where the picture is a rounded card.
- **The same screen turns into the editor** once a picture is taken or chosen. The picture stays exactly where it is, the tab bar goes away, and the save button and "Send til" take its place. The X goes back to the live camera, and so does sending. When Minner is the only place ticked, the memory opens instead, and closing it leads back to the live camera. The camera runs only while its tab shows, and the app never starts on it by itself.
- **The partner's avatar is in the top right corner of the camera**, level with the X. The buttons below start one place further down, and the same goes for the editor and a camera opened from a chat. When the avatar is away, put away or moved to the left, the buttons move up. They never move while the person draws, moves words or records.
- **A camera button for the Lock Screen** joins the two call buttons. App Lock still asks first.
- **A camera opened from a chat keeps working as it does now** and sends straight there. Only the central camera shows the list.
- **Deg is a button under your own picture on Us**, where Story is today, and carries Deg's badge. The page is the same, with a back button. Tapping the picture still opens your story when you have one, and otherwise opens Deg. The Story button goes away, so stories start from the camera tab.
- **Texts that say "under Deg" say "under Deg i Oss" instead.** The developer approved this for the location question. The encryption steps, the privacy footnotes and the App Review notes need the same change.
- **The things to try card teaches where Deg is.** Its first row is "Pynt på profilbildet", because it is quick and fun. The row goes to the top of Us and outlines the Deg button in pink for a moment. When the person taps Deg, the "Pynt på profilbildet" row there gets the same outline. The row is ticked once they have picked a decoration.
- **"Send et bilde fra kameraet" replaces "Legg ut en story"** on the same card. It opens the camera tab.
- **Everyone who already uses Paeonia sees the outline around the Deg button once**, the first time they open the new version, with no text or pop-up. People who finished or hid the card never see its rows.

The sketch is on the developer's Mac: `~/repo/paeonia-sprint/design/central-camera/agreed.png`.

Pictures of the camera tab are in the same folder: `1-proposals.png` (A), `5-A-where-deg-is.png` and `6-teaching-deg.png`.

### Where it starts in code

`StoryComposerView` is the camera and editor that stories and view-once messages share. It takes one `StoryComposerDestination`, so sending to several places at once is new work. The view-once rules are in [view-once](docs/features/view-once.md).

## Small leftovers in location sharing

Found on 28 December 2026 while fixing "turning sharing off always wins". They wait, unless one turns out to be bigger than it looks. In all three, sharing stays off when in doubt.

- A phone whose clock is more than 5 minutes fast can't turn sharing on.
- If a phone learns behind App Lock that sharing was turned off elsewhere, the first tap on "on" after unlocking is refused with the notice. The second tap works.
- After a pause that ended while the phone was offline, turning sharing off and on again can need one more tap.
- Pausing during a call shows the notice about the IP address on top of the open box with "Fortsett å dele", and covers that button until the notice goes or is closed.

## Small leftovers in memories

Found on 28 December 2026 while fixing edits and photos that never got sent. All of them wait.

- An old title can come back. The person changes a memory's date twice without internet, while their partner changes the title and picks the same date as the first change. The first edit then has nothing left to send, the second one has the revision the server expects, and it carries the old title. 1.0.2 and 1.1 do the same. It comes from the phone guessing the next revision (`MemoryDataServiceCommands.swift`).
- A change the server refused in 1.0 or 1.1 never gets the mark "Ikke sendt" after the update, and disappears after seven days. In practice only a memory with more than 500 photos causes it.
- A visit memory can look saved without being sent. It takes a lost answer after the server put the memory into the partner's, a photo removed before that try and another one after it, and a partner who then deletes the shared memory. The person's own copy stays on their phone, but it never goes anywhere. In 1.0.2 and 1.1 it doesn't get through either (`discardRemovedCreate`).
- After a lost key, a removed photo that never reached the server makes the phone ask about it every 1 to 5 minutes while the app is open. That costs little.
- A new memory, or a photo added to one, can stay unsent when the photo went up but the rest didn't, and 30 days pass before the next try. It takes a connection that drops between the two, or a memory with several photos where only some went up. The memory looks saved on the person's phone, and the partner never gets it. The only sign is a line under "Ubekreftede endringer" in the encryption settings. The server then answers `23505` to the photo, because it has it already and no longer knows the upload (`create_pending_media_upload`). Uploading the photo again under a new ID would fix it, but a careless fix can bring back a removed photo. If the first try did arrive and its answer was lost, the photo may have joined another memory of the same visit or call, and someone may have removed it there. The new upload would then put it back. A fix has to ask the server for the memory first, and leave visits and calls alone.
- An edit or a note on a memory both have can stay unsent. It takes one try that failed, and then 29 days without the app open or without a subscription. The person sees their change on their own phone, their partner keeps seeing the old text, and the only sign is a line under "Ubekreftede endringer". New memories and added photos do go, because the server takes each ID only once. An edit has no such protection, and after 30 days the server can't say whether the first try arrived. Sending it again could put an old text over what the person or their partner wrote since.
- When the server already has a memory that the person deletes, a comment, a title or a note that still waits on it goes out just before the deletion. The partner can see it for a moment.
- A new memory can go with an old one of the same visit or call. It takes a person who deletes the old memory, makes a new one right away, and a server that answers the deletion with an error three times in a row, or once after two tries that lost their connection. The new memory then stops waiting (`MemoryDeletion.swift`), can arrive first, join the old one and be deleted with it. The three tries take 5 to 9 seconds. Counting only real answers needs a new field in the store. About eight tries instead of three would cover a few minutes.
- When both phones made the memory of the same call, the partner's photos can go with a deletion. Both phones give that memory the same ID, so the person may not know that the partner's photos are in it.
- If the person deletes a memory just as it finishes joining the partner's, with the delete question open at that moment, their photos come off the partner's memory. Comments that have moved stay there and still go out (`takeTheirPart` in `MemoriesViewModel+VisitJoin.swift`).
- The Look back card on Us comes straight from the server, so it can briefly show a memory whose deletion still waits to be sent.

## Small leftovers in chats

- The first message in a new chat can't be deleted while another message waits behind it, because the first one creates the chat. The app says "Sendes fortsatt. Prøv å slette igjen når den er sendt.", and the partner gets the message. It takes two messages written without a connection in a chat nobody has written in. 1.1 does the same (`otherMessagesWaitForThread` in `ThreadChatService+Deleting.swift`). The queue can now let the next message create the chat (`handOnTheChat` in `ThreadChatWithdrawal.swift`), but only when the first one has been tried. If deleting one that hasn't been tried did the same, the app wouldn't have to refuse.
- A finger that rests on a voice message's slider for about 0.3 s before it pulls opens the message's menu instead. Seen on the DevPhone on 2 January 2027. The code is the same as in 1.1. The long press in `ThreadChatListController+Gestures.swift` should make an exception for the slider.
- After a start without a connection, pictures come by themselves, but it can take up to 20 s after the connection is back, because they wait for the encryption check. The check waits for the live connection or its own timer. If the network coming back also started the check in `EncryptionAccess`, most of the wait would go. Measured in 13 rounds on the DevPhone on 2 January 2027.

## Small leftovers in stories

Found on 28 December 2026 by reading, never seen. A story the person deletes just as it finishes posting can stay with the partner while the person no longer sees it. It takes three things within a few seconds: the post succeeds before the deletion is noted, the deletion sent straight afterwards fails, and the subscription ends before that try is over (`deleteIfPosted` in `StoriesViewModel.swift`, `forgetTakenBack` in `PostStoryPendingOperationHandler.swift`). The phone could look for marks without a waiting post when it opens, and delete those stories.

Found on 30 December 2026 by reading, never seen. A story the person deletes after a try that got no answer can still reach the partner, if that try is so late that it gets to the server after the deletion. The deletion has an ID of its own, so it doesn't stop the late try, but it would if it used up the story's operation ID first, the way a chat message does (`deleteTakenBack` in `PostStoryPendingOperationHandler.swift`, `ThreadChatWithdrawal.swift`).

## An old story that was never sent

Decided on 28 December 2026: it stays as it is. A story written without a connection posts itself when it can, also after days, and doesn't ask first the way a chat message does.

## Small leftovers in the chat list

Found on 28 December 2026. 1.0.2 and 1.1 do the same.

- Found by reading, never seen. If the person deletes a waiting message in the same moment as the server's answer to it arrives, its words can come back on the chat's card until the delete has gone. If the connection drops right then, that takes until it is back (`confirmSent` in `ThreadChatPendingOperationHandlers.swift`).

## Small leftovers in the corners

When a swiped row in You slides back, its outer corner goes from 20 to about 25 for a third of a second (`PaeoniaRowBackground`). A row that has just become the last one in its list shows iOS's own corner for one frame.

## Words a tapped notification takes away

Found on 29 December 2026 by reading, never seen. A tapped notification, our own banner or Siri can close a form with words that are only on the screen. 1.2.0 makes a link wait for an edited memory, the chat's own camera, a problem report, the note when reporting a partner, a request to correct data and a photo's description. These are left:

- A new profile name, profile photo or nickname in You. The eight links that close You take it (`SettingsView.swift`).
- A correction of a sent chat message. The sent message is unchanged. The chat then comes back in "Editing message" with an empty field, and text typed before the edit isn't put back (`ThreadChatComposer+AttachmentDraft.swift`).
- The person's own word in Story chain's dare (`StoryChainDareSheet.swift`).
- Starting a call, also from Siri, Recents or a contact card, or a tap on the partner's avatar closes a countdown title, a story note, the title of a planned call and the chat camera's picture (`CallOverlayModel.swift`, `MainTabView+Presence.swift`). Answering a call closes nothing.

## A streak payment on a phone two accounts share

Found on 29 December 2026 by reading, never seen. If the app starts without a connection, another account's unfinished streak payment can show the screen "Vi har fått betalingen din" to the person who is signed in now. It goes when the sheet is opened again. Nothing can be paid or lost by it (`StreakRestoreViewModel.swift`).

## Small leftovers in sending

Found on 29 December 2026 while iOS took over the sending of files. All of them wait.

- A view-once message can stay on "Sender" when its file is refused quickly for a whole day, or when three tries run out of time with the app open. Every failure before the message itself is sent should say "Ikke sendt" (`recoverUnsent`, `ThreadChatService+Deleting.swift`).
- After three lost connections, one real error from the server is enough to let the next message in the chat pass. Tries without a connection count toward the three that let it pass. Counting only real answers needs a new field in the store (`goes(before:)` in `PendingSyncOperationTypes.swift`).
- When iOS starts the app without a screen, the first screen still runs behind the scenes, with its live feeds. 1.1 does the same when a silent notification starts it.
- A memory with more than about 300 files stops with the app closed, and goes on when the person opens it. The server gives out 300 upload addresses an hour. The hourly refresh that takes in shares (`wakeIfSharesWait` in `BackgroundSending.swift`) could run the queue for these too.
- After a change of keys, up to 100 files start at once.
- Photos in a memory can be sent twice when a film that started with them takes over three hours. The server clears files that nothing has used by then.
- After "too many requests", the film of a deleted memory goes on until the memory's next try, 1 to 7 minutes later. With the app closed it can go to its end. It uses data for nothing, but the memory isn't sent. `stopTransfersWithoutWrite` could count a new memory with a deletion behind it as abandoned.
- Photos can stay in the partner's memory of a visit although the person deleted theirs. The memory joined the partner's and the answer was lost. Then the person removed a photo on another device, and the phone tried again before they deleted the memory. The phone looks for the memory under its own ID, doesn't find it, and gives the uploads and the write new IDs (`renewUploads`). The new write counts as never tried, so the deletion only happens on the phone. If the person deletes nothing, the renewed memory can't get through either, because the server has the other photos already. That part goes for calls too. The fix: for a visit or a call that has been tried, repeat `create` once before renewing. The server answers from its receipt if it has the memory. Otherwise it refuses because of the missing file, and the phone renews as today. Traced by reading, never seen.

## Small leftovers in the share menu

Found on 29 and 30 December 2026 while the share menu was made.

- Paeonia isn't in Safari's list when a picture is open on a page of its own. Safari then sends the picture and its address as two items, and the rule in `ios/PaeoniaShare/Info.plist` doesn't match that. A wider rule means trying every way of sharing again. Until then the picture can be saved to Photos and shared from there.
- With both a story and a chat ticked, nothing says that a link goes only to the chat.
- If the app closes just after it has queued a share, and the queue has sent all of it before the share is noted as taken, the person is told it wasn't sent. It was, and nothing goes twice. `isQueued` in `ShareInbox.swift` must then also count sent writes, which needs a new lookup in the queue.

## Two questions that look different from the rest

Found on 29 December 2026 by reading. Deleting a planned call, and throwing away a video message just recorded, ask in a menu from the bottom. Every other question of that kind is a box in the middle (`docs/ios/design.md`). The places are `CallPlanEditor.swift` and `CallVideoMessage.swift`.

## A Focus while Paeonia is closed

Found on 29 December 2026 in iOS's log. "Vis meg som opptatt" in a Focus works only while Paeonia is running, also in the background. If the app is closed when the Focus begins or ends, iOS has nothing it can start, and the app catches up the next time it opens. An App Intents extension, a small part of the app that iOS can start by itself, would fix it (`ShowBusyFocusFilter.swift`). It would need the account and the encryption keys from the App Group.

The first time 1.2.0 opens on an iPad without this Focus filter, it saves that the person is free. If their iPhone's Focus shows them as busy just then, the partner sees them as free for the rest of that Focus. It can happen once on each iPad.

The app also takes every error from iOS as "no Focus" (`catchUp()`). If iOS failed for another reason during a Focus, the partner would see the person as free until the app checks again. Nobody has seen it happen. The safer way is to treat only `SetFocusFilterIntentError.notFound` as free and change nothing on any other error. First check on a phone that iOS gives `notFound` when no Focus has the filter, or a busy that should end would stay.

## A tapped notification opens behind an open sheet

Seen on 29 December 2026 on a simulator. 1.0 and 1.1 do the same. Someone who has a sheet open and taps a notification sees nothing happen. The chat, or whatever the notification is about, is there once they close the sheet. Seen with letters, a new memory, the dates and the camera opened from a chat. A link closes only the screens it knows (`closeModals` in `MainTabView+DeepLinkScreen.swift`), and these four are not among them. Nothing is lost, and what the person had written stays.

Closing whatever is open from outside is the wide fix, and it touches every sheet in the app. A smaller one lets each of the four close itself when a link is about to open. Letters come first, because people read them for a while.

## The card about notifications

The developer chose on 29 December 2026: the card that asks "Vil du få varsel når ..." moves the page down instead of covering its top buttons, and it waits while the person is in Kamera, also in the editor. It comes when they go to another tab, and waiting never counts as "Ikke nå". The words and how often it asks are as before.

It comes as the drawing screen closes after a sent drawing, and stays on every other page until it is answered. After "Ikke nå" it can come once more, on a later day, when the person answers the daily question before their partner ("Vil du vite når ... svarer?"). After the second time it never comes again.

With very large text the card can fill the screen. When a page would have less than 170 points left, it stays where it is and the card lies over it until it is answered, as in 1.1 (`PageCard.swift`).

Left: a memory saved while the card is up lands its print about half a card too high before it grows into the photo (`MemoryPrintStage.swift`). The moment is drawn in its own window, which doesn't know about the card.

## The camera doesn't say that the phone is full

Decided on 29 December 2026: it waits until after 1.2.0. When the phone has no room left, the camera says only "Kunne ikke sende. Prøv igjen." (`camera.send.failed`). Nothing is lost or sent halfway, and the picture and the ticks stay, but trying again fails every time. It should say what to do, in the words the data export already uses: "Frigjør litt plass på enheten og prøv igjen." (`privacySafety.dataExport.diskFull`). Not tried: a recording that fills the phone while it runs.

## A silent video when iOS keeps the microphone

Found on 30 December 2026 by reading, not tried. During a Paeonia call the camera says that the video gets no sound. If iOS refuses the microphone for another reason, such as an ordinary phone call, the video is just as silent and nothing says so (`record` in `StoryCamera.swift`). First find out whether iOS does refuse it then.

The editor also shows the button that turns a video's sound off when the video has no sound. 1.1 does the same (`StoryEditorModeControls.swift`).

## Small leftovers on the pages

Found on 29 December 2026 while going through every page. All but the first are cosmetic, and 1.1 has most of them.

- A partner without a name is "Partner" on Us ("Partner svarte på …") and "Partneren din" in Chats. 14 places share the word.
- In a small iPad window, the window's own buttons cover the start of "Sjekk sammen" and part of the icon in the notices. Other bars step aside with `containerCornerOffset`.
- At the largest text size with extra controls on, on a 375 point wide iPhone, the map button covers the end of "For 24 min siden" on Us.
- At the largest text size, the word under a small call ("Samtalen") is taller than its capsule (`PresencePlacePill.swift`). Seen on 30 December 2026. The code is the same in 1.1.
- A bar at the bottom of a page can be measured one line too low at a large text size, and then its button runs off the screen. SwiftUI measures `.contentMargins(for: .container)` without the margins, so a label that fits the whole width but not the width inside the margins gets room for one line too few. "Neste spørsmål" in the topic rounds did this and was fixed on 1 January 2027 with `paeoniaReadableWidth(in:)`. About 120 places use the same margins. None of the other 46 pages looked at in Norwegian that day showed it, and English was not looked at.
- In a call, VoiceOver may miss most of the page. Seen once on 30 December 2026, on the DevPhone at the largest text size, after the call's small window had been outside the app: a tool that reads what VoiceOver gets found 6 elements until the call ended. A new call gave 34. The cause isn't known, and VoiceOver itself wasn't on. Try it with VoiceOver, and look at `accessibilityViewIsModal` in `CallOverlayWindow.swift`, which is as in 1.1.
- A streak that can't come back says "Fristen har gått ut" twice.
- VoiceOver reads the partner's weather and battery with "og" twice, and the "Ikke nå" buttons in Games don't say which game they belong to.
- The app writes "Us → You" in some texts and "Us › You" in others.
- "Report a problem" has no title when it opens from Games.
- After a visit is saved, the visit form can suggest a very long next one. Seen on 30 December 2026: after a visit on 24 December it suggested 13 January to 8 February. The last day seems to move along when the first day is set again. Not checked in 1.1.
- Without a connection, the list in Chats says "Noe gikk galt" under Temaer, when the topics haven't been fetched. It should say that the phone is offline. Not checked in 1.1.
- The description of your own drawing is written from the right edge, and the title of the form is cut off ("Beskrivelse av tegnin…"). It takes the alignment from the row it opened from (`MediaAlternativeEditor.swift`). It shows only with extra controls on.
- If the window changes size while someone draws on a picture, as on an iPhone Duo or in an iPad window, the drawing slides off its place and "Angre" goes grey. The next stroke or "Ferdig" puts it right, and the finished picture is correct (`StoryEditorModel.screenDidChange`).

## Small leftovers on the iPhone Duo

Seen on 29 December 2026 on the simulator with iOS 27.2, where everything new in 1.2.0 was looked at folded and unfolded. The larger faults are fixed. Nobody has tried a real Duo. The video call that lies on its side is in `docs/features/calling.md`.

- The "Noe gikk galt" page in Games slides up under the title at every unfolding (20 of 20). It is iOS's `.defaultScrollAnchor(…, for: .alignment)`. In an empty app two ways held: `.defaultScrollAnchor(.center, for: .sizeChanges)`, or scrolling back to the top when content that fits has moved. Not in the shared `PaeoniaScreenScroll`, because onboarding uses it.
- Folded, the fields in "Nytt minne" sit 8 points further left than the progress bar and "Lagre". `paeoniaReadableWidth(in:)` centres the column without regard to uneven side margins, and many screens use it. 1.1 has it too.
- Fold with the keyboard up in the memory title in "Send til", and the title is half hidden behind "Send" until the next letter.
- Unfolded, Chats and Memories have no title at the top, though Games has. `DailyChallengeView` and `MemoriesScreen` drop it wherever the width is regular, because an iPad's tabs lie over it. The Duo's tabs stand at the side, so `tabBarPlacement == .topBar` would be the right question. 1.1 has it too.
- During a call, the partner's message lies over the line that says what time it is with them. An ordinary iPhone has room for both. 1.1 has it too.
- Unfolded, the small call lies over half of a game's top buttons until it is moved.
- The faces on Us stay away for up to three seconds after a fold while the couple's places are loading, for example without a network (`portraitsStoppedWaiting` starts over). 1.1 hid them for as long as the loading took.

## A button too high in a sheet after the iPad is turned

Found on 29 December 2026 on an iPad simulator with iOS 27.2. Use the keyboard and close it while the iPad stands upright, turn it to the side, and open a sheet with a button at the bottom. The button then sits as high as if the keyboard were still there. In "Send til" it covers "Bare oss", and in "Velg bildene" it covers half of "Ta bilde". Pulling the sheet up by its handle uncovers the row, and turning the iPad while the sheet is open puts the button right. Turning it the other way, or with the keyboard still up, does no harm.

Nothing in the app sets that room, and two sheets built in different ways do the same, so iOS probably keeps the keyboard's old height. An empty test app would prove it. The code of "Velg bildene" is the same in 1.1. A sheet can ignore the keyboard while none of its fields is in use (`.ignoresSafeArea(.keyboard)`), as the chat does under its menu. It would have to cover every sheet with a button at the bottom, and be filmed on an iPhone, because the button then moves on its own when the keyboard closes.

## Spotlight forgets the couple when a locked phone starts the app

Found on 29 December 2026 by reading, never seen. 1.0.2 and 1.1 do the same. iOS can start Paeonia while the phone is locked, as when the partner calls. The app then empties everything it has given Spotlight and Siri. After the unlock, a search for a memory, a date or a message finds nothing until Paeonia is opened again. `SiriAppContext.access()` answers "no access" on a locked phone, which is right for Siri. `SiriEntityIndexer.pass` takes the same answer for a couple that is gone.

Leaving the index alone while the phone is locked is not the fix. When the partner takes a message back, a silent push clears it here, often on a locked phone, and its words would stay in Spotlight until the app runs again. So the index has to follow what the app holds on a locked phone too. App Lock, signing out and the end of a relationship must empty it as they do now.

It isn't known what Core Spotlight does with a change while the phone is locked, because the index is protected until the unlock. That takes a phone with a passcode, which neither a simulator nor the DevPhone has.
