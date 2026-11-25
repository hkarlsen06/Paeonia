# Game hub artwork

The standard for the pictures on game cards (Games tab, and the Us tab while the partner is in a game) and the daily question card. Check a new or changed card against it before it ships. Make the objects with the `paeonia-illustrations` skill, which holds the style block and the camera.

## The series

- **Each game card's backdrop comes from its own objects** (`GameHubPalette`), so the series comes from the objects and the camera, not from a shared room. There is no haze, no light rays, no bokeh, no sparkles and no floor. That calm keeps the cards from looking generated.
- **Only the daily question card keeps a painted room** (`GameHubBackdrop`).
- **Few objects.** The main object and at most two props that belong to the game.
- **The main object stands at the same spot on every card**, so the cards line up as you scroll.

## The canvas

A card's picture is laid out on a 1024 by 1536 pixel canvas, as wide as the card and anchored at the top. The hub's shorter cards and grid tiles scale and crop this same canvas (`PaeoniaIllustratedCardLayout.Scene`), so the zones hold everywhere.

| Zone | Pixels from the top | Rule |
|---|---|---|
| Badge | 0 to 200 | Backdrop only. Keep 60 pixels between the badge and any object. |
| Objects | 200 to 640 | The main object stands centered with its lower edge at 640, at most 440 pixels tall and about 510 to 600 wide. Props stand beside it, lower edges at or above 640. Keep 110 pixels from both sides, beats included. |
| Gap | 640 to 720 | Nothing. The partner chip sits under it. |
| Text | 720 to 1536 | The name, the status line, the button and the links. |

## Contrast

- `GameHubPalette` caps each color's luminance, so no picture can make the text faint. The cap, the text shadow and `GameHubPaletteTests` hold the same numbers. Change them together.
- On the daily question card, `art_asset.py text` checks the text against the room. The script holds the same numbers as `PaeoniaIllustratedCardLayout` and `GameHubBackdrop`. Change them together.
- The status line is white, not pink, because pink text can't keep 4.5:1 on a pink backdrop without a heavy shadow, and the card's pink glow already marks your turn.
- A dark object gets a light rim so it stands out from the backdrop.

## The beat

The scene is the final frame of the game's moment with one element left out, and the app animates that element. Each card's code holds its beat, in the game's hub artwork view or, for Piccante, `PiccanteHubModel`.

- Give the beat's spot as fractions of the object image (`GameHubPlacement.point`), measured on its pixels, so it lands at every size.
- An element that moves across an object must share its camera, so cut it out of the object's own image. The Ludo pawn is cut from the Ludo board for that reason.
- The beat plays once when the card appears, within about 2 seconds. With Reduce Motion the card starts on its last frame and the backdrop stands still.
- Words are drawn in code from the String Catalog. Objects have no text.
- The daily question card's envelope holds the partner's answers, so its seal breaks only once they can be read.

## Checklist

1. Open the hub with the `games-hub-partner-here`, `games-hub-board-games` and `games-hub-quiet` developer scenarios. Look at the full cards and the grid tiles on the narrowest iPhone and on iPad.
2. The zones hold, and the badge keeps clear of the objects.
3. The backdrop differs from its neighbors when the objects differ, and the objects stand out. After a change to the palette, the cap or where the text starts, `GameHubPaletteTests` and `art_asset.py text` pass.
4. The beat lands on its spot, and the last frame reads as one picture.
5. The objects match the set: the same camera, light and finish.
