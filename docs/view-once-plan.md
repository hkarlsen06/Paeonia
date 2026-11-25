# View-once photos and videos in chat

A person takes a photo or video in the couple chat with the story camera and editor, and sends it to view once. Their partner opens it once, and then it is gone from both phones and the server. Either partner can keep it in the chat while it is still there. A kept one becomes a normal photo or video message with "Saved by Robin" under it.

## Decisions

- **Every chat.** The camera button sits next to the microphone in the chat composer. It shows wherever a message can be written, and a view-once message can be the one that starts a chat, as a voice message can. A view-once message is one photo or video, with no text, no reply and no edit. Nobody can reply to one either, since a quote would show the picture.
- **One view.** The partner opens it once. There is no replay. The sender never sees the picture again after sending, unless someone keeps it.
- **Keeping it.** The partner can keep it while it's open. The sender can keep it until the partner opens it, from the message's menu. Keeping turns it into a normal message for good. The server allows the partner's keep for 10 minutes after the open (`VIEW_ONCE_SAVE_WINDOW_MS`), so a keep queued offline behind its open still lands.
- **Gone means gone.** Ten minutes after the open, unless it was kept, the server unlinks the media and queues it for storage deletion (`finish_view_once`). Both phones evict their cached copies when they see the message opened or expired. A signed URL is refused for an opened or expired message, and for the sender while it is unopened.
- **Screenshots.** We can't stop them, so the copy never promises it. When the partner takes a screenshot or records the screen while it's open, the chat shows "Robin took a screenshot" under the message.
- **Unopened for 30 days.** It expires, and its media is deleted the same way. The chat shows that it was never opened.
- **Notifications.** A view-once message notifies like any other message, with the same text that never shows the picture.
- **"Download my data".** A view-once message is the sender's own `thread_messages` row and is exported with its view-once fields. Its media is exported only while it still exists.
- **Reports.** Reporting stays available on a partner's view-once message, as on every partner message.

## Backend contract

`thread_messages` gains optional fields:

| Field | Meaning |
| --- | --- |
| `view_once` | `"unopened"`, `"opened"` or `"expired"`. Absent on a normal message, including one that was kept. |
| `view_once_expires_at` | Set only while unopened, to `created_at` plus 30 days. Index `by_view_once_expires_at`. |
| `view_once_opened_at` | When the partner opened it. |
| `saved_by_user_id` | Who kept it in the chat. |
| `screenshot_at` | The first time the partner took a screenshot or recorded the screen while it was open. |

- `threads:send_thread_message` takes `p_view_once?: boolean`. With it, the message has exactly one image or video, no body and no reply.
- `threads:act_on_view_once_message({ p_message_id, p_action, ...clientOperationArgs })`, with `p_action` one of `"open"`, `"save"` and `"screenshot"`, replay-safe through `runClientOperation`, built from `lib/functions.ts`.
  - `open`: the partner only, while unopened. Sets `opened`, `view_once_opened_at`, clears `view_once_expires_at`, and schedules `finish_view_once` after the save window. Opening an opened message again does nothing.
  - `save`: the sender while unopened, or the partner while unopened or within the save window after the open. Clears the three view-once fields and sets `saved_by_user_id`. Saving a kept message again does nothing. Too late refuses with `view_once_gone`.
  - `screenshot`: the partner only, while unopened or opened. Sets `screenshot_at` once.
- The hourly cron `expire-view-once-messages` expires unopened messages past `view_once_expires_at` and removes their media like `finish_view_once`.
- The message projection returns `view_once`, `saved_by_user_id` and `screenshot_at`. An opened or expired message returns no media and no media ids.

## App

- `StoryComposerView` takes a destination (`StoryComposerDestination`), so the same camera and editor post a story or send a view-once message. The chat's destination turns the editor's `StoryPostMedia` into a `ThreadChatAttachment` and sends it with `viewOnce`.
- `ThreadChatMessage` gains `viewOnce`, `savedByUserID` and `screenshotAt`. The pending operation `act_on_view_once_message` carries open, save and screenshot, and updates the local cache at once, so opening works offline. A keep only adds "Saved by you" on the phone. The card stays until the server returns the message with its media, because neither phone may still have the file.
- The partner's phone downloads an unopened message's media when its row appears, so it opens without waiting and without a connection. The viewer fills the screen, queues the open, and only then shows the picture and "Save to chat". It closes on a tap or a swipe down. Closing an opened one without keeping evicts the cached copy. A link signed before the open stops working at the open.
