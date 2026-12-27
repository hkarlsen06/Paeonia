# Ideas for the next update

Ideas the developer wants to pick up after 1.1. Nothing here is approved to build: agree on the open questions with the developer first, then move the result to `docs/features/`.

The update after 1.1 has the working name 1.3.0. Its fixes come first and land on `main`, and the central camera is planned for the same version. The version number stays at 1.1 until the developer says otherwise, because `main` goes out as 1.1 if Apple rejects the one it has. The list of fixes is on the developer's Mac, at the top of `~/repo/paeonia-sprint/keep/astra-review-1.1.md`.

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
- **A camera opened from a chat or from Story keeps working as it does now** and sends straight there. Only the central camera shows the list.

The sketch is on the developer's Mac: `~/repo/paeonia-sprint/design/central-camera/agreed.png`.

### Open

1. **Where does the camera live?** The developer's first idea is a tab in the middle, but the tab bar already has five. The developer opens Minner more often than Deg, so the agent's suggestion is to keep Minner and move Deg behind the profile picture. Us has little room at the top, and a tap on your own picture there already does something.
2. **Is Paeonia a place to take pictures, or a place where the two of you are and sometimes take one?** A camera in the middle says the first. The developer isn't sure yet.
3. **Can the list be tried before the tabs change?** It needs an entry point people see without thinking of stories, since forgetting them is the problem. A camera button on the Lock Screen is another option, and it is faster than any tab.
4. **Which icon saves to memories?** The developer suggested a download icon or a memories icon. The agent prefers the memories icon, because the editor can already save to the phone's photo library and a download icon reads as that.
5. **Does the icon save at once with the date as the title, or ask for a title first?**

### Where it starts in code

`StoryComposerView` is the camera and editor that stories and view-once messages share. It takes one `StoryComposerDestination`, so sending to several places at once is new work. The view-once rules are in [view-once](docs/features/view-once.md).
