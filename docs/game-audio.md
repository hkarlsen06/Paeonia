# Game audio standard

Every bundled `GameSound` shares one file loudness, measured as a phone speaker plays it, and `CallSound` has a louder one. Playback levels describe an effect's role (`GameSound+Levels.swift`), so a new recording never needs its own volume number. `ios/Scripts/normalize-game-sounds.py` owns the numeric limits.

The game sounds are measured on the band an iPhone speaker plays, over the loudest 10 ms. An R128 meter (LUFS) counts the bass a phone speaker drops and averages a 20 ms click over 400 ms. By that meter Win landed 7 dB above the days-together count's last tick, yet the developer heard the ticks as far louder (2026-11-30). The 10 ms window is the one that fits both of the developer's observations of Tick against Win. A sound that can't reach the loudness without a limiter peaks at the ceiling and stays quieter, so no sound is ever louder than the rest at the same level. Heartbeat is the one today, because its body is below the speaker's band.

## When a sound plays

A sound marks something that happened: a move landed, the partner did something, a reveal resolved, a letter opened. Handling gets only the haptic: picking a row, pressing a button or toggle, hovering a column, dragging a pin or a line, picking up the die. Sounds on every touch are what make people turn sound off, and the haptic already confirms the touch (sound pass, 2026-11-27).

- The partner's moves and turns sound, because the person may not be looking.
- A result uses one meaning in every game: `win` for a match or a win, `bonus` for close, `soft` for a miss or a loss. `nudge` only means the partner did something.
- A designed reveal can tick its count-up or its letters, quietly, because the ticks lead to the result.

## Switches

The You tab's Settings, Sounds has two switches, kept on the phone (`SoundGroup`). Game sounds covers everything in `Features/Games`. Sound effects covers every other `GameSound` and the pairing celebration, and code outside `Features/Games` must say `play(in: .app)` (`scripts/check-repo-rules.mjs`). Call sounds have no switch, because a call needs its ringback and its connected and ended cues.

## Files

- Game sounds are mono. Call sounds are stereo with the same sound on both channels, because `AVAudioPlayer` plays a mono file on the first output channel only, and on an upright iPhone that is the earpiece.
- The ring keeps a louder file than the other call sounds (`FILE_LOUDNESS`), because it is the partner's ringtone and has to carry across a room. The connected and ended sounds were far too loud at the ring's level, so the developer had them lowered on 2026-11-26.
- The ringback is quieter still and struck softer, because it repeats for as long as the call rings.
- `PairingGather` and `PairingRelease` are outside the normalizer. They are one piano phrase, so they share one gain and keep their balance. They play at full volume, and Release peaks at the game ceiling, which puts it about 2 dB above an `event` sound on the speaker. Pairing is the app's biggest moment, and only a limiter or a new render could lift it further.
- Call sounds are measured in LUFS, with shorter clips padded to 400 ms, because they play through the earpiece, AirPods or a car as often as the speaker, and each was set by ear. Normalizing keeps every file's frame count and timing.
- The ring and the ringback are each one whole 2.5-second period. The system call UI loops the ring as the ringtone, and `CallRinger` repeats it every 2.5 seconds in the app. With equal periods, two phones ringing in one room keep the same distance apart instead of drifting (2026-11-22). Change `CallRinger.period` and both cues' lengths together.
- Call cues sit an octave above most game sounds, because a phone speaker plays little below about 600 Hz. A mono ringback on A4 was barely audible held to the ear.

## Playback

- Use `level:` only when the same sound has a different role. `intensity:` shapes a bounce or replay, and must never compensate for a file's loudness. Variants have no random gain.
- Outside a call, game sounds play in the ambient session, so the silent switch mutes them. During a call they play in the call's engine, whose session ignores the silent switch.
- Call sounds play at `CallSoundPlayer.speakerGain` (0.8), above the game levels, because a call plays through a car or AirPods as often as the speaker and the ringback must be heard over the room. On the earpiece they play at `CallSoundPlayer.earpieceGain` (0.1). At 0.3 the earpiece was still too loud. The developer chose 0.1 on an iPhone 18 Pro Max on 2026-11-22.
- In every game, the partner coming in plays the rising `nudge`, and leaving plays the falling `leave` (`gamePartnerSounds`), the developer's call on 2026-11-26. Both play at the `hint` level, about 13 dB below a turn's `nudge`, because they are only hints. At the event level they sounded like a concert (the developer's call, 2026-11-27).
- A turn cue only taps, without the nudge, when the partner's move that hands over the turn already sounded on this phone, such as a board game piece landing or a Piccante bite. A rematch the partner started and a Piccante partner's hide still play the nudge, because nothing else sounded (the developer's call for board games, 2026-11-26, and for Piccante, 2026-12-03).
- Every turn plays the same `nudge`. `uplift` is a lift from `nudge`, the same notes a whole step higher, and only makes sense heard as a step up from it. It means something built up, so it never stands in for `nudge`. Alternating the two made one turn sound bigger than the last (the developer's call, 2026-11-26).
- The app never normalizes a user's voice messages, recordings or music.

## Checks

After changing a sound file, run from the repository root:

```sh
python3 ios/Scripts/normalize-game-sounds.py --write
python3 ios/Scripts/normalize-game-sounds.py --check
```

The script needs FFmpeg. `ios/Scripts/game-sounds-inventory.json` lists the variant count of every `GameSound` case, so update it when you add or remove a variant. The pre-commit hook checks the staged audio, so stage the normalized file after `--write`.

## Making the sounds

- `swift ios/Scripts/melodic-sounds.swift` renders the melodic cues, `Stamp` and `ConnectFourDrop` on macOS's GS SoundFont, then normalizes them. Every pitched sound stays in F major, and the call cues use only F, A and C, because the ring and the ringback can sound at once when the partners share a room. On 2026-11-22 a ringback note clashed with the ring, and the developer heard it.
- `ios/Scripts/app-sounds.json` lists every sound. Entries marked `recorded` keep the file in Resources: the melodic cues, the detent sounds, Send's recording, Flip, Piccante's CC0 recordings (sources in `ios/Scripts/sound-sources.md`) and the pairing cues. `python3 ios/Scripts/app-sounds.py` renders the rest with [earshot](https://github.com/Leonxlnx/earshot) and writes the inventory.
- `uv run ios/Scripts/detent-sounds.py` makes the detent sounds, the profile the developer chose on 2026-11-25 because the earlier Tick sounded harsh. The clicks are struck resonators in F. Fold, Page, Slide, PiccanteBite and PiccanteSniff are the earlier recordings moved toward the same tone, and Heartbeat layers the earlier recording with a struck body that a phone speaker plays. The developer kept the earlier Send and LudoCapture.
- `Flip` is the first synthesized flick (`git show c4673ed59:ios/Scripts/game-sounds.swift`), normalized on 2026-11-05. The developer heard all three versions on 2026-11-27 and kept it over the earshot card and the piano-pass mix, because it is snappier.
- `uv run ios/Scripts/wave-sound.py` makes `Wave`, the screen wave's sound. The developer heard four candidates on the real wave on 2026-11-27 and chose two layered: the felt piano and celesta in front, a pad and a harp run about 9 dB behind. It plays at the `interaction` level, because they found it a little loud for something sent many times a day. Its notes follow the wave's front, which is a pure function of the style, so a change to `widgetDrawingSend`'s timing needs the sound made again.
- `PairingGather` and `PairingRelease` are one piano phrase rendered on 2026-10-29 (`git show 0c8fdd8b8:ios/Scripts/pairing-sounds.swift`). The developer tried an earshot riser and bloom on 2026-11-21 and asked for the piano back on 2026-11-23, because it sounded much better.
- Install earshot at the commit the files were made with:

```sh
uv tool install --python 3.12 "earshot[listen] @ git+https://github.com/Leonxlnx/earshot@7a7f7c5c70d4a763a1eca4b3666af7c77e313f97"
```

- Keep an earshot figure's notes at or below D#6, the felt piano's top note, or earshot moves the piano an octave and the two layers stop matching.
- You can't hear a sound as an agent. Check it with `earshot match FILE "WHAT IT SHOULD SOUND LIKE"`, and ask the developer to listen on the same output route.
