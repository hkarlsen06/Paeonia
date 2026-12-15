# Guess my spot

One partner sends a photo from their library, and the other drops a pin where they think it was taken. The reveal flies from the guess to the real spot and scores by distance. Norwegian "Gjett hvor". Shared rules are in the `paeonia-games` skill.

## Why this game

It is about the couple's own places, and each round is a memory the sender chose for the partner. It needs no written content, so both languages get the same game from day one.

## Decisions

- **Photos from the library only, with no camera button.** The couple may share live location on the Us map, which would give a fresh photo away, so the game is about where you were.
- **The spot comes from the photo**, and the sender always sees it on a map before sending and can move it. A photo without a location opens the map near the sender's home.
- **The spot, the place name and the date reach the guesser only with the reveal**, because each would give the spot away.
- **The game needs no location permission and no full photo library access.** It reads the location from the picked file. Screenshots and videos are left out of the picker.
- **The partner watches where the guesser looks, never where they tap** (2026-10-27). The locked guess reaches the sender through Convex, in the reveal.
- **Scoring on a log scale** (2026-10-27). Every 10 times closer adds the same points. GeoGuessr's world scale gave nearly every guess near home almost full points, and most photos come from near home, so the street, the neighbourhood and the town now decide the round. A guess within a photo's own location error scores full points.
- **Both reveals end on the streets around a spot.** The guesser's ends at the real spot, however far the guess was, because the place is the sender's memory. The sender's runs the other way and ends at the guess, so the moment belongs to both.
- **For an encrypted couple, the server never sees a spot, place, date or guess** (2026-12-14). The sender seals the spot, place and date, and the server hands that envelope to the guesser only after storing their sealed guess. A phone that has opened both reports the distance, the server scores it, and the first report stands. The server keeps distances, points and totals, so it still learns how close each guess was.
- **The guess map starts on the whole world**, so it hints at no region.
- **Only sending counts toward the streak**, as in Consensio.
- **The sender may delete a round** once both partners have seen its reveal. The points stay, because taking them back would change a score the partner already saw.
- **"Our guesses" is the game's map**, so it isn't confused with the Memories "Our places" map. Guessed rounds also show on "Our places", marked as from the game, and never count in its countries and cities.

## Open question

Whether the check screen needs a place search for photos without a location. The map opens near home, which helps for photos taken at home but not on a trip.
