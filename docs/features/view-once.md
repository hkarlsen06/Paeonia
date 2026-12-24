# View-once photos and videos in chat

A person takes a photo or video with the story camera and editor and sends it to view once. Their partner opens it once, and then it is gone from both phones and the server. Either partner can keep it in the chat while it is still there, and it becomes a normal message with "Saved by Robin" under it. `backend/convex/lib/viewOnce.ts` holds the server rules.

## Decisions

- **Every chat.** The camera sits next to the microphone wherever a message can be written, and a view-once message can start a chat. It is one photo or video with no text, no reply and no edit. Nobody can reply to one, since a quote would show the picture.
- **One view.** No replay. The sender never sees the picture again after sending, unless someone keeps it.
- **Keeping it.** The partner can keep it while it is open. The sender can keep it until the partner opens it. The partner's keep still lands for a while after the open, so a keep queued offline behind its open is not lost.
- **Gone means gone.** Once that window closes, unless kept, the server deletes the media. Both phones evict their copies. A signed URL is refused once it is opened or expired, and for the sender while it is unopened.
- **The opened mark.** The partner's phone downloads the picture before it tells the server that it was opened, so the mark depends on the app. A modified app could look without marking it.
- **Screenshots.** We can't stop them, so the copy never promises it. A screenshot or screen recording while it is open shows "Robin took a screenshot" under the message.
- **Left unopened**, it expires and its media is deleted. The chat shows that it was never opened.
- **Notifications** read like any other message and never show the picture.
- **"Download my data"** exports it as the sender's own message, with its media only while that still exists.
- **Reports** stay available on a partner's view-once message.
