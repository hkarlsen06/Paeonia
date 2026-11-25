# Recorded sound sources

Provenance of the recorded game sounds that came from outside Paeonia. Each file is cut from its author's original at the source interval listed, then normalized under `docs/game-audio.md`. `app-sounds.json` marks them `recorded`. `ios/Scripts/detent-sounds.py` later moved PiccanteBite, PiccanteLift and PiccanteSniff toward the detent profile, starting from these edits.

Common bite processing: extraction, downmix, resampling, DC removal, second-order 40 Hz high-pass, 2 ms fade-in, 18 ms fade-out and peak normalization to -3 dBFS. No pitch shift, layering, time stretch, reverb or synthetic mouth sound was added to the bites. The rice-cake source already includes its author's mix.

## GameSoundPiccanteBite1.caf

Imported from `bites/bite-a.wav`.

- Source: https://freesound.org/people/ursenfuns/sounds/535012/
- Author: ursenfuns
- License: CC0 1.0 Universal.
- License URL: https://creativecommons.org/publicdomain/zero/1.0/
- Original title: Crunchy Bite
- Download: original WAV, https://freesound.org/people/ursenfuns/sounds/535012/download/
- Edits: source interval 0.340 to 0.940 s; common bite processing listed above.

## GameSoundPiccanteBite2.caf

Imported from `bites/bite-b.wav`.

- Source: https://freesound.org/people/black_trillium/sounds/752128/
- Author: black_trillium
- License: CC0 1.0 Universal.
- License URL: https://creativecommons.org/publicdomain/zero/1.0/
- Original title: Eating A Biscuit or Cookie
- Download: original WAV, https://freesound.org/people/black_trillium/sounds/752128/download/
- Edits: source interval 1.670 to 2.230 s; common bite processing listed above.

## GameSoundPiccanteBite3.caf

Imported from `bites/bite-c.wav`.

- Source: https://freesound.org/people/SammygoodTunes/sounds/844811/
- Author: SammygoodTunes
- License: CC0 1.0 Universal.
- License URL: https://creativecommons.org/publicdomain/zero/1.0/
- Original title: crunch
- Download: original WAV, https://freesound.org/people/SammygoodTunes/sounds/844811/download/
- Edits: source interval 0.045 to 0.565 s; common bite processing listed above.

## GameSoundPiccanteBite4.caf

Imported from `bites/bite-d.wav`.

- Source: https://bigsoundbank.com/manger-une-biscotte-s0407.html
- Author: Joseph SARDIN
- License: CC0 1.0 Universal.
- License URL: https://creativecommons.org/publicdomain/zero/1.0/
- Original title: Eat a Rusk
- Download: https://bigsoundbank.com/UPLOAD/bwf-en/0407.wav
- Edits: source interval 0.040 to 0.600 s; common bite processing listed above.

## GameSoundPiccanteBite5.caf

Imported from `bites/bite-e.wav`.

- Source: https://freesound.org/people/Anthousai/sounds/398756/
- Author: Anthousai
- License: CC0 1.0 Universal.
- License URL: https://creativecommons.org/publicdomain/zero/1.0/
- Original title: apple - bite 01.wav
- Download: original WAV, https://freesound.org/people/Anthousai/sounds/398756/download/
- Edits: source interval 0.860 to 1.440 s; common bite processing listed above.

## GameSoundPiccanteBurn1.caf

The Wilhelm scream, played when someone bites the chili. The developer asked for it on 2026-11-22.

- Source page: https://freesound.org/people/qubodup/sounds/813308/ (Wilhelm Scream, by qubodup)
- Cut from: https://freesound.org/people/craigsmith/sounds/675810/ (S38-01 Man eaten by alligator; screams [Wilhelm screams], by craigsmith)
- License: CC0 1.0 Universal on both pages.
- Origin: craigsmith digitized the Sunset Editorial effects library from tapes in the USC Cinema archive (https://blog.freesound.org/?p=1515). The scream was recorded for Warner Bros. in 1951. The developer accepted the scream's unclear rights on 2026-11-22.
- Download: the 128 kbps MP3 preview, https://cdn.freesound.org/previews/813/813308_71257-hq.mp3
- Edits: resampled to 44.1 kHz; mono; second-order 70 Hz high-pass; 3 ms fade-in and 120 ms fade-out; normalized under the game audio standard. 1.75 seconds.

## GameSoundPiccanteLift1.caf

Imported from `lift.wav`.

- Source page: https://freesound.org/people/golovlev.sound/sounds/632220/
- Author: golovlev.sound
- License: CC0 1.0 Universal.
- License URL: https://creativecommons.org/publicdomain/zero/1.0/
- Original title: paper, thin, tracing, blueprint, rustle.wav
- Download: original WAV, https://freesound.org/people/golovlev.sound/sounds/632220/download/
- Edits: Extracted source interval 3.650 to 4.070 s; downmixed to mono; removed DC; 70 Hz high-pass and 5500 Hz low-pass, both second-order; 3 ms fade-in and short fade-out, longer 120 ms release for sizzles; peak-normalized to -3 dBFS; converted to 44.1 kHz signed 16-bit PCM WAV. No synthesis or reverb.

## GameSoundPiccanteSniff1.caf

Imported from `sniff.wav`.

- Source page: https://freesound.org/people/spookymodem/sounds/202101/
- Author: spookymodem
- License: CC0 1.0 Universal.
- License URL: https://creativecommons.org/publicdomain/zero/1.0/
- Original title: Sniffing.wav
- Download: original WAV, https://freesound.org/people/spookymodem/sounds/202101/download/
- Edits: Extracted source interval 1.640 to 1.870 s; downmixed to mono; removed DC; 70 Hz high-pass and 5500 Hz low-pass, both second-order; 3 ms fade-in and short fade-out, longer 120 ms release for sizzles; peak-normalized to -3 dBFS; converted to 44.1 kHz signed 16-bit PCM WAV. No synthesis or reverb.

## GameSoundPiccanteHide1.caf

Imported from `hide.wav`.

- Source page: https://freesound.org/people/Mafon2/sounds/360646/
- Author: Mafon2
- License: CC0 1.0 Universal.
- License URL: https://creativecommons.org/publicdomain/zero/1.0/
- Original title: Paper drawn with rustle
- Download: original WAV, https://freesound.org/people/Mafon2/sounds/360646/download/
- Edits: Extracted source interval 1.020 to 1.320 s; downmixed to mono; removed DC; 70 Hz high-pass and 5500 Hz low-pass, both second-order; 3 ms fade-in and short fade-out, longer 120 ms release for sizzles; peak-normalized to -3 dBFS; converted to 44.1 kHz signed 16-bit PCM WAV. No synthesis or reverb.
