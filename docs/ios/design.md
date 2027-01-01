# iOS design

The `paeonia-product` skill says how Paeonia should feel. This guide turns that into rules for screens.

There is one plum-led theme. Do not design separate light and dark appearances unless the developer reopens that decision. Dynamic Type, Reduce Motion, contrast and VoiceOver still apply inside the theme. Components may use custom shapes, spacing, materials and pressed states, but keep native behavior, gestures and accessibility. Create a component only when a real screen uses it.

## Tokens and cards

Use the semantic colors in `Shared/DesignSystem/PaeoniaColors.swift` and the shared spacing, radii, typography, motion, haptics, buttons and cards in `Shared/DesignSystem/`. A one-off spacing value needs a reason and a named local constant.

Each color has one job:

- The accent marks only what a person can tap, and a card that waits for them. Decoration uses `paeoniaOrnament`, a finished step `paeoniaSuccess`, the person's own avatar, marks and pieces `paeoniaMe`, and the partner's `paeoniaPartner`.
- Error colors are for errors. Ending a call, declining and deleting use `paeoniaDestructive`, and recording uses `paeoniaRecording`. An error state also says what went wrong in words or with an icon.
- Inks are drawing pens. An illustration paints with `PaeoniaPalette` hues, so it keeps its look when a role changes.
- A lighter version of a color is a `PaeoniaShade` step (`.paeoniaShade(.subtle)`), never a new opacity. Shadows use `paeoniaShadow`, not black.

`scripts/check-repo-rules.mjs` enforces the last two points.

Every corner is a role in `PaeoniaRadius`, never a number:

- A card has one corner (`card`, 20), whether it is tall, a tile or a single row. So does a text field or a photo that stands on its own. The rows of a grouped list get it from `paeoniaRowBackground()`, because iOS rounds them with 26.
- What sits inside a card is sharper (`inside`, 8).
- Only buttons and small labels are pills (`button`, `chip`). One line of text makes the pill, and a longer text keeps the same ends.
- Paper that someone writes on has `paper` (12), and a panel that slides in has `panel` (28).
- A real thing, such as an envelope, a letter, a board or the drawing canvas, keeps the shape it has.

Use a card only when the frame means something, such as a distinct repeated item, a modal or a tool. Do not wrap ordinary screen content in cards. Feature cards compose `PaeoniaCard`. A screen that explains something before it asks, such as a permission or a consent, uses `PaeoniaPrimerLayout`, which draws the points in a `PaeoniaPointsCard`. `LocationSharingPrimerView` is the reference. These sheets fit on screen without scrolling at ordinary text sizes, in both languages, so keep each title to one line where you can and check the longer language with `--language nb`.

A card or row that a tab badge counts wears a waiting edge for as long as it counts, wherever it shows, so the badge points at what it counts. The edge is pink (`.attention`), or lavender (`.partnerWaiting`) for a partner's answer that opens once this person answers too. The counts are `badgeCountsForUser` in `backend/convex/lib/badges.ts`. A story is the exception. An unseen story shows as the "New story" badge on the partner's avatar.

While someone has a story on Us, their avatar there shows the newest one instead of their picture, for both partners (the developer, 2027-01-01). The picture comes back when the story is deleted or a day old, and it stays when the story can't be loaded. Seeing the story in the avatar doesn't count as opening it.

## Layout

- Put primary actions near the bottom when that helps thumb reach. Use `paeoniaBottomBar` so the keyboard covers the action bar. Use `keyboardDoneBar` with the field’s focus state to reserve room for dismissal above the keyboard. Only inputs that belong above the keyboard, like a chat composer, ride up with it. The exception is a page whose whole job is one short text, such as the title of a new memory (`NewMemoryPage.keepsBarOverKeyboard`), where the next step stays one tap away.
- A screen that can show a keyboard sets its background with `paeoniaScreenBackground()`. A plain `.background` stops at the keyboard's top edge, and black shows beside the keyboard's rounded corners.
- Chats, Games and Memories use inline navigation titles. You centers the Paeonia mark in its toolbar. Us keeps the streak on the leading side and the distance in the middle of its map header.
- The cards on Us share their lines. The round icon centers on a 32-point column, the words start 12 points after it, and a chevron ends on the card's own padding. The question, the cards, the calendar and the drawing all come in 20 points from the screen's margins (`homeCardInset`), so they end on the same two lines. At accessibility text sizes they take the whole width. The icon and the chevron center on all the lines between them, however many there are.
- Text right above or below a rounded container looks as if it hangs outside the corner when both start on the same line, so the two sit the corner radius divided by pi apart (`PaeoniaRadius.labelInset`). Pick one way for the whole page. When the label is the only text that starts at the margin, bring it in with `paeoniaLabelInset`. When a title or other text starts there too, leave the text and move every container and full-width button out with `paeoniaMarginOffset`. Centered text, system list headers and text inside a card need neither. Nor does a container whose scroll view ends at its sides, which would cut it off.
- Every letter and note lies on the same pink paper with its grain (`PaeoniaPaper`), written on with `paeoniaPaperInk`. Only the envelope is white.
- Today's question on Us has no card, and its title is centered. Until it is answered, the sealed envelope and a pink note that says "Answer now" stand side by side under it, about as tall as each other and leaning opposite ways. When both have answered, the envelope moves to the middle and opens there.
- Without a map, the faces, the heart, the question and its note grow with the room Us has to spare (`HomeMapLayout+Room`), up to a fifth, so the page doesn't look empty. The note bubble, the pills and the status by the faces keep their size, because bigger ones look like a phone set to large text. What grows goes back to its usual size before a gap gets smaller than its smallest, and above the XXL text size nothing grows. The calendar and the drawing keep their size.
- Once today's question is answered, the partner's answer lies under its title on a pink note (`DailyNote`) that is only as wide as its longest line. The note lies askew by 1 to 2.5 degrees, always the same way for the same words. The space under it is counted from its lowest corner. An empty outline stands for an answer that has not come, and a folded note for words that are not shown.
- The paywall lets its purchase controls scroll at accessibility text sizes, or when they would take more than half the height.
- Sheets are for focused tasks. Do not nest sheets more than one level.
- The app shows no scrollbars. The root hides them, but sheets and covers don't inherit that, so give a new `ScrollView` `.scrollIndicators(.hidden)`. `paeoniaGroupedList` already does it.
- The root decides the shell: signed out, onboarding, unpaired, paired or paywalled. A feature screen never decides auth, pairing or paywall state.

## iPad and the Duo

Build one adaptive layout, not a separate iPad design. The app can run at any width, from a narrow Split View column to full landscape.

- Use `PaeoniaReadableScroll` for a full page with a centered column and side margins. It measures the column at the width the text will wrap to. Applying container margins to a stack inside a scroll view can leave the last lines or buttons out of reach. Use `.paeoniaReadableWidth()` for bottom button bars and columns that already have their margins. Welcome, onboarding, paywall, pairing and the permission primers use the narrower `focusedContentWidth`, which `PaeoniaScreenFrame` and `PaeoniaEmptyStateView` already apply.
- Never size from the device type. An unfolded Duo has a regular width but is still an iPhone to `userInterfaceIdiom`.
- In an iPad window the close and resize controls sit in the top leading corner. A navigation bar keeps clear of them. A screen that draws its own top row puts `.containerCornerOffset(.leading, sizeToFit: true)` on it.

## Tap targets

A `.plain` button takes taps only on what its label draws, so a 44-point `frame` around a glyph needs `.contentShape(Rectangle())` after it, unless a filled background covers the frame. In a compact row, put `paeoniaTapTarget()` on the label, so the target reaches into the row's padding without making the row taller. A text-only action in a bottom cluster gets a button-sized target and button spacing.

## List rows

Rows use primary text and tint their icons `paeoniaAccentPrimary`. The You menu draws its rows with `SettingsMenuLabel`, which lays out its own icon tile, because a system `Label` puts its icon column 4 points off the row's content inset. Pushed settings screens use plain glyphs. Only irreversible destructive actions, such as leaving the relationship or deleting the account, are red.

Who wrote a line is shown with their avatar as its first character (`AuthorLine`), not with "You" or a name, and VoiceOver still says it in words.

## Long lists

A list that grows with use, such as conversations or memories, builds its rows up front in a `VStack`, or in `PaeoniaAdaptiveGrid` instead of an adaptive `LazyVGrid`, and pages in through `onScrollNearEnd`. A lazy container guesses the height of rows it has not built and corrects the guess on screen, so rows of different heights make the scroll hitch. A lazy container is fine for rows of one fixed height and for short fixed sets.

## Motion and haptics

Motion is calm, fast, interruptible and respects Reduce Motion. Most interactions stay under 0.3 seconds. Use the shared button styles for a quick press and a spring release. Under Reduce Motion a press changes opacity in place. Screen entrances use `PaeoniaMotion.entrance`, state changes use `stateChange`, and travel across the screen and breathing loops use `standardCurve`. A drag settles with `dragRelease`, and a flick counts as much as a long drag. A small mark appears with `.paeoniaPop`. A decoration ends on the same touch that operates the control beneath it. Set the initial scroll position before revealing a destination. Once the person interacts, drop any pending automatic scroll or optional prompt. Under Reduce Motion there is no parallax, large transition or looping decoration.

An entrance that runs when a view appears animates its own modifiers with `.animation(_:body:)`. Do not use `.animation(_:value:)` there. It also animates the screen's first real layout, so each part glides in from where the empty first pass put it. `screenEntrance(order:)` and `launchEntrance(order:)` already do this for a screen's cascade.

These moments are deliberate:

- The wave after a sent drawing or story, the drawing's flight to the widget and the full-screen arrival before the paywall.
- The seal breaking and the envelope opening on today's question, the note coming out of it, and the answer moving into the chat.
- The check and petals when Things to try is finished.
- The heart between the portraits opening into Us when the person who started the couple taps Continue (`UsArrival`), and Us fading in after the joiner's first day.
- The couple's flower: opening once for each of them when both have answered a question for the first time, and moving to where it stands today when a screen that counts down opens (`Features/Flower/`). It opens with the days alone. It never wilts and never shows that someone did too little.
- The edge of Just us peeking in, to show the swipe or because the partner opened it.
- A new memory arriving on its screen right after the person saves it in Memories (`Features/Memories/Moment/`). Three styles take turns: the photo coming up out of its paper, a print laid down, and the form turning over like an album page. A touch ends it, it makes no sound, and it never plays for the partner's memory or an edit.

If one gets in the way of a touch, fix how it handles the touch. Ask the developer before you remove, shrink or shorten one. The arrival before the paywall is the one moment a touch can't skip.

Haptics go through `PaeoniaHaptics`, never straight from a feature view. None fires repeatedly while browsing. Key moments, such as pairing, a shared reveal, a saved memory or a milestone, may be stronger than ordinary controls. Never use haptics for streak pressure. Showing a destructive confirmation has no haptic. Celebrate only moments that matter, and without confetti.

## Errors and confirmations

Routine saves and queued uploads show no status, even offline. Show a failed-send warning and a retry only when the person can act. A drawing not yet sent may say "Not sent yet".

Transient errors and notices go to the shared bottom banner (`PaeoniaBannerCenter`, `.paeoniaBanner`). Do not add inline red error panels or system alerts for recoverable errors. Keep a full-screen error only when the whole screen cannot continue, with a retry.

Confirmations, such as clear canvas, delete account and leave relationship, use the centered `.alert`, never `.confirmationDialog`. The title states the action. The message states the consequence and whether it can be undone. The destructive button is a verb with the `.destructive` role, and cancel uses `.cancel`.

## Wordmark

Show `Paeonia` as a standalone app name with `PaeoniaWordmark`. A target that cannot import it copies the mark-left, serif, semibold treatment. Inside a sentence, `Paeonia` takes the surrounding style.

## Accessibility

[The accessibility release gate](../release/accessibility.md) lists what must pass before a release. Every screen follows these rules:

- Support Dynamic Type. Do not put text in fixed-height containers or truncate emotional or legal text. Use `minimumScaleFactor` only on constrained visuals such as widgets and countdowns.
- Label every control and every piece of relationship state for VoiceOver, and hide decoration. Never rely on color alone.
- Voice answers and chat recordings show playback controls, state and duration, and failed playback or upload shows text. They offer an author-written transcript that stays with the recording through drafts, uploads, cache, reveal and export. External transcription needs explicit consent.
- Drawing is never the only way to do a required action.

## Widgets

A widget is a glanceable display, not a drawing canvas. Its only interactions are light ones, such as opening the drawing screen. The drawing takes most of the space, supporting elements stay small, and it holds up in tinted mode and every supported size. An empty widget invites without guilt: "Draw something for them", never "They are waiting for you".
