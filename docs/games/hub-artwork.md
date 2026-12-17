# Game hub artwork

The standard for pictures on game cards and the daily question card. Check a new or changed card against it before it ships. Make the objects with the `paeonia-illustrations` skill.

- **A game card's backdrop comes from its own objects** (`GameHubPalette`), with no haze, light rays, bokeh, sparkles or floor. That calm keeps the cards from looking generated. Only the daily question card keeps a painted room (`GameHubBackdrop`).
- **Few objects.** The main object and at most two props that belong to the game. The main object stands at the same spot on every card, so the cards line up as you scroll.

## The canvas

The picture is laid out on 1024 by 1536 pixels (`PaeoniaIllustratedCardLayout.Scene`). The hub's shorter cards and grid tiles scale and crop this canvas, so the zones hold everywhere.

| Zone | Pixels from the top | Rule |
|---|---|---|
| Badge | 0 to 200 | Backdrop only. Keep 60 pixels between the badge and any object. |
| Objects | 200 to 640 | The main object stands centered with its lower edge at 640, at most 440 tall and about 510 to 600 wide. Props stand beside it, lower edges at or above 640. Keep 110 pixels from both sides, beats included. |
| Gap | 640 to 720 | Nothing. The partner chip sits under it. |
| Text | 720 to 1536 | Name, status line, button and links. |

## Contrast

- `art_asset.py text` checks the daily question card's text against its room. Its numbers copy `PaeoniaIllustratedCardLayout` and `GameHubBackdrop`. Change them together.
- A dark object gets a light rim so it stands out from the backdrop.

## The beat

The scene is the final frame of the game's moment with one element left out, and the app animates that element.

- Give the beat's spot as fractions of the object image (`GameHubPlacement.point`), measured on its pixels, so it lands at every size.
- An element that moves across an object must share its camera, so cut it out of the object's own image. The Ludo pawn is cut from the Ludo board for that reason.
- The daily question card's envelope holds the partner's answers, so its seal breaks only once they can be read.

## Checklist

1. Open the hub with the `games-hub-partner-here`, `games-hub-board-games` and `games-hub-quiet` developer scenarios. Look at the full cards and the grid tiles on the narrowest iPhone and on iPad.
2. The zones hold, and the badge keeps clear of the objects.
3. The backdrop differs from its neighbors when the objects differ. After a change to the palette, the cap or where the text starts, `GameHubPaletteTests` and `art_asset.py text` pass.
4. The beat lands on its spot, and the last frame reads as one picture.
5. The objects match the set: same camera, light and finish.
