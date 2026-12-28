# The central camera

The camera is the middle tab. The person takes a picture first and chooses where it goes afterwards. What the developer decided, and what they turned down, is in [NEXT.md](../../NEXT.md) until the camera is released.

## Sending

- "Send til" (`CameraSendSheet`) can tick several places. Nothing is ticked when it opens, because a wrong tick could send a story as view once.
- `CameraSender` gives each ticked place its own ids, its own copy of the file and its own write in the outbox. All the writes and the memory go into the phone's database in one save, so either every place is queued or none is. After that each place sends, waits and fails alone.
- The picture belongs to the relationship it was taken in. The privacy token is taken when the camera opens, so a breakup or a sign-out before the save stops every place.
- From the tap on Send until the save, the picture is also kept as an unsent draft (`CameraUnsentPicture`). If the app closes in between, the next visit to the camera opens the editor with it. Nothing sends it by itself.
- When the phone can't save a send, for example because it is full, "Kunne ikke sende" stays over the buttons until the person taps it away or tries again. The picture and the ticks stay.
- After Send a small line over the shutter says where the picture is going (`CameraNote`), or that it goes when the phone is online. Saving in Memories at once shows one in the editor. It is an exception to the rule that ordinary sends show nothing, because the picture disappears at once. It says "Sendes" and not "Sendt", because the picture may still be on its way.
- "Bare oss" beside Minner is still view once in the chat. The memory is a separate copy, so opening one never removes the other.
- The questions listed are the three newest that both have answered. A question from a private topic, or from a topic this phone doesn't know yet, is never listed.
- A camera opened from a chat sends straight to that chat (`ThreadChatViewOnceDestination`) and has no list.

## The camera

- The camera runs only while its tab shows and App Lock isn't covering it. A picture in the editor stays when the person visits another tab.
- The shutter must feel instant, so nothing the person sees or feels waits for the camera. The haptic plays as the finger lifts, and the editor opens on the viewfinder's latest frame (`StoryCamera.still()`). The finished photo fades in over that frame a few tenths of a second later. The person can draw, write and press Send meanwhile. Sending and saving wait for the photo, so the frame itself never leaves the phone. Don't make the camera faster by turning its processing down. That gives more grain in dim light.
- iOS may turn frames before it hands them out, and an iPhone 18's front camera needs another turn than its back camera. `StoryCamera.Frame.angle` turns only what is left. A still that lies wrong makes the editor lay the photo out in the wrong shape, so check both cameras on a real iPhone 18 after a change there.
- The viewfinder counts as live only when a frame has come (`StoryCamera.start(_:)`). iOS can say that the camera runs while it shows nothing. Without a frame within a second the camera starts over once, and after four seconds without a picture the screen says that the camera is unavailable, with "Prøv igjen" ("Try again"). A picture that comes later takes that away. This is a safety net. The developer saw a black viewfinder once, and nobody has made it happen on purpose since: on 28 December the version without it also came back every time on an iPhone 18 Pro, after tab changes, photos cut short, other apps and Apple's camera.
- iOS turns the light off when the microphone joins the camera. `StoryCamera` turns it on again, and the button follows the light's real state. With the light on, the microphone isn't made ready in advance, so a video can start a little later.
- The tab bar, at the top on an iPad, takes its room with it over a few frames. `StillRoom` gives the camera and the editor the room each has when the bar is still, so "Send til" and the shutter never jump as they swap. The offline notice ("Du er frakoblet") lies above the tab and takes the status bar's room, so `StillRoom` counts from where the tab starts, and the clock stays white over the notice.
- The partner's avatar has a place in the top right corner (`StoryTopRow`), also in the editor and in a chat's camera. The buttons move only while nothing is being drawn, moved or recorded.
- Done in the drawing tool is marked `.finishButton`, and no notice from the partner covers it. Beside it the avatar shows only the face and its marks. From the other side a notice stops before it.
- The Lock Screen button (`CameraControl`) opens `paeonia://camera`, so App Lock, sign-in and the paywall come first. Its symbol, `PaeoniaCamera`, has a heart for a lens so it isn't taken for the phone's own camera button.

## Finding You

You is no longer a tab, so the app shows where it went. `YouPage` holds the outline around the button on Us. A phone that was signed in before this version shows it once, and "Pynt på profilbildet" on the things to try shows it each time.
