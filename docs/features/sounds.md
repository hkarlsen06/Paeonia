# Sounds

Every bundled `GameSound` shares one file loudness, measured as a phone speaker plays it, and `CallSound` has a louder one. Playback levels describe an effect's role (`GameSound+Levels.swift`), so a new recording never needs its own volume number. `ios/Scripts/normalize-game-sounds.py` owns the numeric limits.

## When a sound plays

A sound marks something that happened: a move landed, the partner did something, a reveal resolved, a letter opened. Handling gets only the haptic: picking a row, pressing a button or toggle, hovering a column, dragging a pin or a line, picking up the die. Sounds on every touch are what make people turn sound off, and the haptic already confirms the touch (sound pass, 2026-11-27).

- The partner's moves and turns sound, because the person may not be looking.
- A result uses one meaning in every game: `win` for a match or a win, `bonus` for close, `soft` for a miss or a loss. `nudge` only means the partner did something.
- A designed reveal can tick its count-up or its letters, quietly, because the ticks lead to the result.

## Switches

The You page's Settings, Sounds has two switches, kept on the phone (`SoundGroup`). Game sounds covers everything in `ios/PaeoniaApp/Features/Games`. Sound effects covers every other `GameSound` and the pairing celebration. Call sounds have no switch, because a call needs its ringback and its connected and ended cues.

## Files

- Keep `PairingGather` and `PairingRelease` in 16-bit stereo Apple Lossless outside the normalizer. They are one piano phrase, so they share one gain and keep their balance. They play at full volume, and Release peaks at the game ceiling, which puts it about 2 dB above an `event` sound on the speaker. Pairing is the app's biggest moment, and only a limiter or a new render could lift it further.
- The ring and the ringback are each one whole 2.5-second period. The system call UI loops the ring as the ringtone, and `CallRinger` repeats it every 2.5 seconds in the app. With equal periods, two phones ringing in one room keep the same distance apart instead of drifting (2026-11-22). Change `CallRinger.period` and both cues' lengths together.
- The ringback keeps its last 0.6 seconds silent. Playback starts in that silence, so the phone's speaker and microphone are running before the first chime. Played from the top, the first chime crackled (the developer, 2027-01-01).
- Call cues sit an octave above most game sounds, because a phone speaker plays little below about 600 Hz. A mono ringback on A4 was barely audible held to the ear.

## Playback

- Use `level:` only when the same sound has a different role. `intensity:` shapes a bounce or replay, and must never compensate for a file's loudness. Variants have no random gain.
- A turn cue only taps, without the nudge, when the partner's move that hands over the turn already sounded on this phone, such as a board game piece landing or a Piccante bite. A rematch the partner started and a Piccante partner's hide still play the nudge, because nothing else sounded (the developer's call for board games, 2026-11-26, and for Piccante, 2026-12-03).
- Every turn plays the same `nudge`. `uplift` is a lift from `nudge`, the same notes a whole step higher, and only makes sense heard as a step up from it. It means something built up, so it never stands in for `nudge`. Alternating the two made one turn sound bigger than the last (the developer's call, 2026-11-26).
- A quiet voice message plays louder (the developer's call, 2027-01-01), because iOS decides how far the music under it is lowered. The app measures and raises it in memory at the tap (`LouderVoice`, `VoiceBoost`). What is recorded, sent and stored stays as it was, and a message that is loud enough plays untouched. The app never normalizes music or other recordings.
- A voice message held to the ear moves to the earpiece, and pauses in place when the phone is taken down (`VoicePlace`). It never goes back to the speaker by itself, because the person chose to hear it alone. Telegram pauses too, and Signal goes on out loud. Turning the sensor off at the ear lights the screen against the cheek, so `EarSensor` waits until the phone is taken down.

## Checks

After changing a game or call sound, run `python3 ios/Scripts/normalize-game-sounds.py --write` from the repository root. It encodes game sounds in mono and call cues in stereo using 16-bit Apple Lossless. The system ringtone, `CallSoundRing.caf`, stays in stereo PCM. The pre-commit hook and CI run `--check`.

## Making the sounds

- `swift ios/Scripts/melodic-sounds.swift` renders the melodic cues, `Stamp` and `ConnectFourDrop` on macOS's GS SoundFont, then normalizes them. Every pitched sound stays in F major, and the call cues use only F, A and C, because the ring and the ringback can sound at once when the partners share a room. On 2026-11-22 a ringback note clashed with the ring, and the developer heard it.
- `uv run ios/Scripts/detent-sounds.py` makes the detent sounds, the profile the developer chose on 2026-11-25 because the earlier Tick sounded harsh. The clicks are struck resonators in F. Fold, Page, Slide, PiccanteBite and PiccanteSniff are the earlier recordings moved toward the same tone, and Heartbeat layers the earlier recording with a struck body that a phone speaker plays. The developer kept the earlier Send and LudoCapture.
- `Flip` is the first synthesized flick (`git show c4673ed59:ios/Scripts/game-sounds.swift`), normalized on 2026-11-05. The developer heard all three versions on 2026-11-27 and kept it over the earshot card and the piano-pass mix, because it is snappier.
- `uv run ios/Scripts/wave-sound.py` makes `Wave`, the screen wave's sound. The developer heard four candidates on the real wave on 2026-11-27 and chose two layered: the felt piano and celesta in front, a pad and a harp run about 9 dB behind. It plays at the `interaction` level, because they found it a little loud for something sent many times a day. Its notes follow the wave's front, which is a pure function of the style, so a change to `widgetDrawingSend`'s timing needs the sound made again.
- `uv run ios/Scripts/arrival-sound.py` makes `Arrival`, the sound of the paywall arrival in onboarding, on `Wave`'s instruments and room. The felt piano is one stream of petals and plays an open fifth, the celesta is the other and brings the third, a harp climbs as they wind together, and the whole F major chord sounds first when the peony opens. Its notes sit on `PaywallArrivalScore`'s beats, so a change to the score's timing needs the sound made again. The developer has not heard this version yet (2026-12-24).
- `PairingGather` and `PairingRelease` are one piano phrase rendered on 2026-10-29 (`git show 0c8fdd8b8:ios/Scripts/pairing-sounds.swift`). The developer tried an earshot riser and bloom on 2026-11-21 and asked for the piano back on 2026-11-23, because it sounded much better.
- Install earshot at the commit the files were made with:

```sh
uv tool install --python 3.12 "earshot[listen] @ git+https://github.com/Leonxlnx/earshot@7a7f7c5c70d4a763a1eca4b3666af7c77e313f97"
```

- Keep an earshot figure's notes at or below D#6, the felt piano's top note, or earshot moves the piano an octave and the two layers stop matching.
- You can't hear a sound as an agent. Check it with `earshot match FILE "WHAT IT SHOULD SOUND LIKE"`, and ask the developer to listen on the same output route.
