# Game audio standard

Every bundled `GameSound` uses the same file loudness reference. `CallSound` has a louder one of its own. Playback levels describe the effect's role, so a new recording does not need a different volume number to fit the app.

## Files

- CAF, 44.1 kHz signed 16-bit PCM. Game sounds are mono. Call sounds are stereo with the same sound on both channels, because `AVAudioPlayer` plays a mono file on the first output channel only, and on an iPhone held upright that is the earpiece.
- Integrated loudness of -26 LUFS for game sounds and -12 LUFS for call sounds (-15 LUFS per channel), within 0.5 LU. The ringback is the exception at -18 LUFS (`FILE_LOUDNESS` in the normalizer), because it repeats for as long as the call rings and at -12 LUFS it sounded harsh in the room. Its figure is played with a softer, darker strike (`axes`) for the same reason.
- True peak at or below -3 dBTP for game sounds and -1 dBTP for call sounds. Peak normalization alone does not meet this standard.
- Measure the entire effect with silence appended to reach 400 ms for shorter clips. This padding is measurement-only. Keep the original frame count and event timing.

`ios/Scripts/normalize-game-sounds.py` owns the numeric limits. It uses static gain when that meets the peak ceiling, otherwise an oversampled lookahead limiter. It measures the final quantized CAF again before accepting it. The script prepares every changed file before replacing originals and leaves files that already conform untouched.

Call sounds (`CallSound` in `ios/PaeoniaApp/Services/Calls/CallSound.swift`) live in `Resources/CallSounds`, one `CallSound<Name>.caf` per case with no variants. The ringback loops, so its file is one whole period, the phrase followed by silence. The ring on the partner's phone is one whole period too, 2.5 seconds, because the system call UI loops it as the ringtone and `CallRinger` plays it again every 2.5 seconds inside the app. The ringback's period is 2.5 seconds as well, so when both phones ring in one room the two loops keep the same distance apart instead of drifting across each other (2026-11-22, the developer's request; it was 3 seconds before). Change `CallRinger.period`, the ring's `length` and the ringback's `length` together. Their figures are rooted on F5, an octave above most game sounds, because a phone's speaker plays little below about 600 Hz. A mono ringback on A4 at -26 LUFS was barely audible on an iPhone held to the ear.

## Playback

`GameSound+Levels.swift` assigns every effect to one level. Its exhaustive switch makes a new sound require a deliberate assignment.

| Level | Gain | Use |
| --- | --- | --- |
| Subtle | 0.3 | Repeated ticks, pawn steps, and the heartbeat of a heart in a call while Paeonia is in the background |
| Interaction | 0.5 | Taps, cards, pieces, lifts and private actions |
| Event | 0.7 | Turns, sent actions, bites, burns and results |

Call `GameSound.tap.play()` or the corresponding effect. Use `level:` only when the same sound has a different role, such as a quieter partner-step cue. `intensity:` is a relative envelope for a bounce, replay or animation, bounded to 0 through 1. Do not use it to compensate for an audio file's loudness. Variants have no random gain variation. `variation:` picks a variant by index, from 0, and holds the last one past the end. Piccante keeps its shared variant selection and playback deadlines. `GameSound.climb` has 10 chromatic steps (`G4` to `E5`), and Draw & Guess aligns them to the end of the word so the final letter always lands on `E5` right before `Chime` resolves it onto `F5`.

Outside a call, `GameSoundPlayer` plays in the app's ambient audio session, so the silent switch mutes game sounds. During a call they play in the call's own audio engine at these same levels. The call's `playAndRecord` session ignores the silent switch, so it does not mute them then. Call sounds play in the call's audio session instead, through `CallSoundPlayer`, at full gain (1.0). That is a call level of their own, above the game levels, because a call plays through a car or AirPods as often as through the speaker, and the ringback must be heard over the room. On the earpiece they play at 0.1 (`CallSoundPlayer.earpieceGain`), also a sound that is already playing when the route changes. At full gain the earpiece played the ringback as loud at the ear as the speaker did, and at 0.3 it was still too loud. The developer found 0.1 comfortable on an iPhone 18 Pro Max on 2026-11-22. The app does not normalize a user's voice messages, recordings or music.

## Authoring and checks

After changing a sound file, run from the repository root:

```sh
python3 ios/Scripts/normalize-game-sounds.py --write
python3 ios/Scripts/normalize-game-sounds.py --check
```

The script needs FFmpeg and FFprobe. The repository's audio CI job installs them. `ios/Scripts/game-sounds-inventory.json` lists the required variant count for every `GameSound` case. Update it when adding or removing a variant. `--check` compares the complete library against that inventory, and the call sounds against the `CallSound` cases. It refuses missing or unexpected files, unknown sound names, incorrect PCM formats, silence and out-of-range levels. `--library game` or `--library call` checks one library.

The pre-commit hook checks changed audio and audio tooling too. It exports the staged checker, inventory and audio into a temporary directory and measures those exact files. Stage the normalized replacement after running `--write`.

## Making the sounds

The 13 melodic sounds (`Chime`, `Win`, `Bonus`, `Soft`, `Wrong`, `Nudge`, `LudoHome`, `PiccanteSameOne`, the 10-step `Climb` scale, and all four `CallSound` cues) plus `Stamp` and `ConnectFourDrop` are rendered deterministically by `swift ios/Scripts/melodic-sounds.swift` using macOS's sampled GS SoundFont (`gs_instruments.dls`) with the same warm felt low-pass filter and room reflections as `PairingGather` and `PairingRelease`. Every melodic sound stays in F major, and the four call cues use only F, A and C so `Ring` and `Ringback` harmonize when both phones ring in the same room. The script normalizes its outputs through `normalize-game-sounds.py` before installing them into `Resources/`.

[earshot](https://github.com/Leonxlnx/earshot) currently makes only `Flip` and the three remaining Ludo effects (`LudoDieKnock`, `LudoDieSettle`, `LudoCapture`) in `ios/Scripts/app-sounds.json` through `python3 ios/Scripts/app-sounds.py`. Pass `--library game`, `call` or `pairing` to render one library. All other entries are marked `recorded` in `app-sounds.json` — the cues rendered by `melodic-sounds.swift`, the trimmed real-world foley recordings (`Tap`, `Tick`, `Send`, `Mark`, `LudoStep`, `Fold`, `Slide`, `Page`, `Heartbeat`), Piccante's five CC0 recordings (`PiccanteBite`, `PiccanteBurn`, `PiccanteLift`, `PiccanteSniff`, `PiccanteHide`), and the two pairing cues — so `app-sounds.py` leaves them untouched. `PairingGather` and `PairingRelease` are one piano phrase, split where the heart bursts: Cmaj9 builds over the 2.4-second orbit and opens into Ab6/9 as the partner appears. The Swift script `ios/Scripts/pairing-sounds.swift` rendered them on 2026-10-29 with the Mac's GS piano, and they are 32-bit float stereo CAFs (`git show 0c8fdd8b8:ios/Scripts/pairing-sounds.swift`). On 2026-11-21 earshot replaced them with a riser and a bloom, and on 2026-11-23 the developer asked for the piano phrase back because it sounded much better.

The sounds aim to be calm. Every tone, from rewards and results to the call cues, is one earshot figure played twice, on the felt piano and on the harp (`voices`), and mixed. Both instruments are sampled recordings, and in the `felt` theme they play the same notes in F major at the same moments. Every pitched sound stays in F major, and the call cues use only F, A and C, because the ringback and the ring can sound at once when the partners are in the same room. A figure's `pitch` is its root, and the figure's intervals are built on it, so check the notes it plays, not only the root. On 2026-11-22 the ringback was rooted on A5, played C#6 against the ring's C, and the developer heard the clash. The pops in Tap, Mark and LudoStep and the thuds of `tap/soft` and `tap/table` have notes too, so their layers set a `pitch` of their own (a layer in `sound` may be an object with its own fields). `ui_pop/step` sounds about 40 cents sharp of its note, so it asks for 511 Hz to land on C5. Wrong falls a minor third from F to D, which keeps it sad inside the key. Keep a figure's notes at or below D#6, the felt piano's top note, or earshot moves the piano's notes by an octave and the two layers no longer match. Taps and moves mix two soft designs (`sound` as a list), turned darker and softer with `axes`. An entry with `pitches` renders one variant per note, in order, and a layer with a `pitch` of its own keeps it, so in Climb the F2 thud stays put while the pop climbs. `tail` fades a tone out over its last 0.6 seconds so it ends there instead of ringing for 4 seconds. Install earshot at the commit the files were made with:

```sh
uv tool install --python 3.12 "earshot[listen] @ git+https://github.com/Leonxlnx/earshot@7a7f7c5c70d4a763a1eca4b3666af7c77e313f97"
```

The script renders each library with one `earshot make --spec` call and stops if earshot's audit flags a take. It mixes each sound's layers, converts them to the formats above, fades the tail at `tail` and cuts or pads the file to its entry's `length` where the app needs an exact one. `"align": "end"` pads before the sound, for a cue whose last moment must land on a beat. It writes `game-sounds-inventory.json` from the game entries' `n` and normalizes game and call sounds in a scratch folder before it replaces anything in Resources. To change a sound, edit its entry (`sound` is an earshot design id, and `earshot sounds --search WORDS` finds one), run the script, and listen. When no design is the sound, an entry gives an earshot `recipe` instead of `sound`, built from the catalogue's parts (`earshot recipe --example`). `Slide`, the letter drawn out of its envelope in the Mail reader, is `slide/paper` stretched to the length of the letter's rise. You can't hear it as an agent, so check it with `earshot match FILE "WHAT IT SHOULD SOUND LIKE"` instead. Listen to changed effects on the same output route, and compare repeated variants, attacks and overlapping cues as well as the measurements.
