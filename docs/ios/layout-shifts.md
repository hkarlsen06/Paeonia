# Layout shifts in the iOS app

20 December 2026. The starting point was `630c87f04`. This pass covers the app in `ios/PaeoniaApp`. It follows changes in the size or position of content a person can already see or touch. The [touch and motion audit](touch-and-motion-audit.md) covers gestures and animations that intercept input.

The source audit followed geometry reads back to the views they size. It also checked loading and failure states, changes to scroll position, lazy rows, image replacement and width breakpoints across the tabs and shared components. The scenarios below concentrate on places where these paths moved something a person could already see.

## The map on Us

The audit found five ways to get a jump on this screen.

* **A card changed height.** The map could turn almost 90° when the camera reached its widest zoom. The camera now gives up a little zoom as the two locations approach vertical. At the widest zoom a marker can stop at the edge. The map keeps its bearing continuous. The two portraits keep their order when the locations line up exactly north and south.
* **A new location arrived.** The old camera could project a new city for one frame, putting the portrait across the map from its destination. The camera and portraits now move together from their last displayed positions. MapLibre and the wide iPad’s Apple Maps backup use the same path. If the cards change during the move, the destination follows the available space. A finger on the interactive map still takes over.
* **The available space changed twice.** The page used to lay out a card, report its height and resize the map again. It now measures the cards, including the extra height of Things to try, before assigning the rest of the page to the map. While the first rows load, the tiles can stay at the foot of the screen.
* **The tiles were offline.** Starting location sharing could put the portraits at their destinations while the opening animation waited for tiles. After 1.2 seconds it took them back to the start. The portraits now follow the same path as the camera, and a known offline connection skips the wait for tiles.
* **The map service came back.** On wide iPads the backup map already had both portraits in place. A successful check used to remove the map immediately and replay the entrance. Home now keeps Apple Maps in place until MapLibre finishes loading underneath it. Both maps use the same landing positions.

The row shown before location sharing, the compact fallback header and the map use the same portrait widths and top edge. They center the row between the edges of the usable area, even when the tab bar is down one side. At accessibility sizes the distance gets a separate line. It appears as the note and portrait below it move down. A change to the text or cards can finish before the camera stops moving. During that time both portraits stay inside the new limits. A person exploring the map can still drag them offscreen.

When the two people exchange sides, the note and time labels can collide before the portraits touch. The labels behind the other person fade as they overlap, keeping their measured space. The battery and weather change sides with a fade and clear the note as they pass. The button that opens the partner’s status stays with their portrait.

On a wide iPad the daily question appears in a column beside the map. A longer question could move the heading sideways and put the last line behind the button while the card grew. The card now reveals the words and the button together in their measured positions. When the same card appears in Chats or below the portraits, it uses the same layout.

Home keeps one active scroll view. A sheet keeps the layout that presented it. If the map service recovers while someone is reading, Home waits for the page to stop at the top before switching from a separate map card to the map header. New cards can appear below the tiles. A card that expires can disappear without promoting a lower card past the reader.

### Repeat the checks

Use the [developer scenarios](developer-scenarios.md) and [recording instructions](verification.md). Inspect the frames around the data change. A cold launch includes the previous screen, the launch cover and the new screen.

| Scenario | What to check |
| --- | --- |
| `home-map-partner-moves` | Watch through the last stop. The portraits should travel between positions, including when they exchange sides. The daily question should hold still at standard text size. At the largest size it should move with the extra line of text as the distance appears or disappears. The note and the time label should stay clear of the distance and question. |
| `home-map-apart` | Pan the map, then choose Show both. The portraits and the map should arrive together. Repeat with Reduce Motion. |
| `home-map-offline`, `home-map-share-location-outage` | Wait until the portraits settle. On an offline connection the background can stay blank. Check the positions again two seconds later. The portraits should have taken one path to their places. Repeat at the largest text size and check the note as the distance appears. |
| `home-launch-one-by-one`, `home-launch-overlapping`, `home-map-share-location` | Let the daily question, visit, and locations load at different times. Watch for a row moving twice for one update, or the map briefly expanding into the space for a row. |
| `home-launch-location-first` | On a landscape iPad at the largest text size, watch the last line of the question and the button as they replace the placeholder. Open the question and close it again. The card and the portraits should be in the same positions as before. |
| `home-partner-leaves-game` | Start at the top, then repeat while scrolled to the mail row. Robin leaves after ten seconds. In the second run the question, countdown and visit should keep their places. Return to the top to see the visit take the lead. |
| `home-map-recovery` | Scroll down, background the app and reopen it. Return to the top. Repeat with the partner status sheet open. The scroll position or sheet should survive recovery. On a landscape iPad, watch the portraits as the map style changes. They should stay in place. |
| `home-first-steps`, `home-unread-chats` | Check that the checklist extends the page and the map has room for the notes and actions above the question. Repeat with long translated labels. |

The offline scenario and the backup map exercise different paths. To check a sustained endpoint failure locally, have the injected map status return a bad server response throughout the sharing and movement scenarios. On a landscape iPad, confirm the Apple Maps credit stays visible through the last stop. After sharing starts, switch to Games and back. The portraits should already be at their destinations. On a phone, the map becomes a separate card. Watch the note and story controls as the header changes. On the Duo’s outer screen, repeat at the largest text setting. Check that the battery stays clear of the system controls. After a move, tap it to open the status sheet.

Two local Swift comparisons used a 450 × 1100 point map view and a 298 point wide framing area. They varied the available height from 1 to 400 points in single-point steps. The camera comparison used 26 horizontal and 31 vertical separations in Mercator coordinates. The largest adjacent bearing change fell from 85.75° to 0.84° over 321,594 comparisons.

A separate check ran the camera and marker fitting code with two sets of marker measurements, nine latitudes and 1,360 pairs of horizontal and vertical separations. Of 9,767,520 adjacent height changes, 355,166 moved a fitted marker by more than ten points before the fixes. None did afterward. The largest step fell from 273.65 to 6.90 points.

The same motion was checked at seven more window configurations, including a narrow phone, the Duo's side inset and an iPad card column. This caught a case near the poles where both places could be far beyond the same edge. A small turn could then swing both portraits along the edge. Projecting them toward the center together keeps their direction while reducing the swing. Across 27,918,828 comparisons the largest step was 9.24 points. These are geometry checks. A device can draw several points of height change in a single frame.

In recordings of `home-map-partner-moves` on a 402 × 874 point simulator, the largest jump between consecutive frames went from 159 to 15 points for Alex and from 191 to 15 points for Robin. The daily question title moved 64 points in one frame before the change and stayed at the same height afterward. These figures count pairs of frames where the landmark could be identified in both. They exclude moments when a portrait was hidden behind the other one.

## Other screens

| Area | What changed | How to check |
| --- | --- | --- |
| Us, Games and Memories on wide windows | The first layout uses the window width. The loading cards in Games and Memories use the same columns as the loaded cards. | Open directly in landscape on iPad. Watch the edges of the first row as it loads. Check the transition to portrait and the regular-width iPhone Duo. |
| Chats and Topics | The question state and topic shelf participate in row changes. Topic cards are measured before placing the next row. | Open `questions` and `topic-private-consent`. Check short and wrapped titles and open a topic. |
| Finished games in chat | The progress indicator stays in the game line until the result arrives. The word trail reports its scaled height on its first layout. The list updates the group and its rows in place. | In `local-flow-game-chat-finished-runs`, open and close a group and its last game. Check the previous messages and reply action. Repeat while reading earlier messages. |
| Games | The hub measures the variable-height rows. Draw & Guess uses the proposed width for both the slots and tiles. Mind Meld chooses its card width before the reveal. | Open `games-hub-your-turn` and `draw-guessing-long-word`. Add a letter and remove it. The other tiles and the canvas should stay put. Check `mind-meld-reveal-near` on iPad. |
| Games on resize | At accessibility sizes a tile gets at least a phone’s width where space permits. The last row stays in view when the number of columns changes at the end of the list. | On a landscape iPad, open `games-hub-quiet`. Increase the text size at the top. Repeat at the bottom, rotate to portrait and back, then restore the original text size. Check that the first or last game is still in view. |
| Board games on iPad | The column beside the board measures the players and actions together. They make room for the result in one move. | In `connect-four-won` and `dots-and-boxes-won-photo`, follow a player and the bet as the score appears. At maximum text size, scroll down to both result buttons. Use `connect-four-first-move` to check the bet field. |
| Draw & Guess on iPad | The side column reserves the space for the score, the reaction row and Continue as the tiles leave. The answer can stay still as each row appears. | Compare `draw-reveal-bonuses`, `draw-reveal-as-drawer` and `draw-reveal-missed`. At maximum text size scroll a long answer and check the hint buttons stay in view. |
| Piccante | The finished board leaves room for the result before the last bite plays. | In `piccante-result`, follow a corner chocolate through the reveal. Check that the note and actions stay hidden until the reveal. |
| Guess My Spot | The photo and map start side by side on wide windows. The progress indicator uses the search button’s space. Previous results stay disabled until the next result arrives. | In `guess-my-spot-guess` with assistive controls, search for a place twice. Watch the coordinate fields while the search runs. |
| Memories and Our Places | The map fits after measuring its controls. Its carousel centers the selected card when the card width changes. MapKit leaves the visible buttons to SwiftUI. | In `memories-map-tab` use the toolbar to open the map, tap a pin and swipe to another card. Tap Show all and rotate the iPad. The overview and selection should survive. In `memories-map-selected`, fold and unfold the Duo while a card is selected, then repeat after panning. |
| Photos in Memories and Mail | The tapped image stays visible as the full photo loads. The controls use their actual height up to half the screen. | Open a photo from `memory-detail`. Check paging and zoom, a failed load and retry, and the controls at large text sizes. |
| Stories and drawing | Story photos and video choose their crop from the available size. The palette measures the space beside the custom color button before laying out its swatches. | Open `story-viewer-own` and `widget-drawing-colors`. Rotate the iPad and recheck the selected swatch, the custom color button and the edges of the image. |
| Grouped forms and offers | Forms set the column margins before measuring the labels. The paywall and streak offer lay out the first screen with the available height. | Open `settings`, `paywall-trial` and `streak-broken` in both orientations. Check the width of the rows and watch the pinned actions as the content loads. |
| You | Busy actions keep their label width. Notification rows reserve space for the real labels and switches. Sent reports are measured a page at a time. | Open `settings-notifications-denied` and `problem-report-history`. Check the switch rows, dismiss the keyboard and scroll through the reports. |

## What to look for in a recording

Follow a fixed landmark such as the daily question title, a tile edge or a game control. One card can legitimately move another when it arrives. Look for a jump to an intermediate position, a reversal without new data, or a displaced control under a stationary finger. Check the recording against the underlying changes in state. A map tile painting, a tap highlight, a clock change and a photo’s black margin can all register as pixel changes without moving a control.

For a new problem, check where the view learns its size. If a parent needs a child's size to place a sibling, measure both in the same layout pass. Keep placeholders and progress indicators inside the space the real control needs. Where a list can grow without bound, keep paging or lazy loading and check the position of a visible row as earlier rows change.
