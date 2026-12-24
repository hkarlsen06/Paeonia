# /// script
# requires-python = ">=3.12"
# dependencies = ["numpy", "scipy", "soundfile"]
# ///
"""Render GameSoundArrival1.caf, the score of the paywall arrival, and normalize it. See docs/features/sounds.md.

Two streams of petals, two voices, on the same GS instruments and room as `wave-sound.py`. The
felt piano is one stream and plays an open fifth. The celesta is the other and brings the third.
A harp run climbs as they wind together over a warm pad, and the full F major chord sounds for the
first time when the peony opens. A soft swell runs into the fold, and the mark lands on its root.

The file starts with the piece's first frame. Every note sits at a beat's start plus an offset,
with the beat lengths read from `PaywallArrivalScore.swift`, so a change to the score's timing
only needs this script run again.

    uv run ios/Scripts/arrival-sound.py
"""
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile

import numpy as np
from scipy import signal
import soundfile

ROOT = Path(__file__).resolve().parents[2]
OUTPUT = ROOT / "ios/PaeoniaApp/Resources/GameSounds/GameSoundArrival1.caf"
SCORE = ROOT / "ios/PaeoniaApp/Features/Paywall/Arrival/PaywallArrivalScore.swift"
SR = 44100
LENGTH = 6.6
FRAMES = int(LENGTH * SR)
TAIL = 0.6
# The background layer, about 9 dB under the front one, as in `wave-sound.py`.
BACKGROUND = 0.35

PIANO, CELESTA, HARP, WARM_PAD = 0, 8, 46, 89
RUN = [65, 67, 69, 72, 74, 77, 79, 81, 84]
NOTES = (
    # The GS piano's velocity only scales its level, so one velocity and a gain per note do.
    [("piano", PIANO, p, 70) for p in (60, 65, 69, 72, 77, 81)]
    + [("celesta", CELESTA, p, 64) for p in (77, 79, 81, 84, 89, 93, 96)]
    + [("harp", HARP, p, 72) for p in RUN]
    + [("warm_pad", WARM_PAD, p, 70) for p in (65, 69, 72)]
)
rng = np.random.default_rng(7)


def read_score():
    text = SCORE.read_text()

    def found(pattern, within, what):
        match = re.search(pattern, within, re.S)
        if not match:
            sys.exit(f"{SCORE.name}: could not find {what}. Update arrival-sound.py's parser.")
        return match

    beats = re.findall(r"case (\w+)", found(r"enum PaywallArrivalBeat\b[^{]*\{(.*?)static func", text, "the beats")[1])
    durations = found(r"static func duration\(of beat: PaywallArrivalBeat\).*?\n    \}", text, "duration(of:)")[0]
    starts, start = {}, 0.0
    for beat in beats:
        starts[beat] = start
        start += float(found(rf"case \.{beat}: ([\d.]+)", durations, f"the length of .{beat}")[1])
    def moment(name):
        """`static let name = time(.beat, offset)`, where the offset may be a sum of constants."""
        beat, offset = found(rf"static let {name} = time\(\.(\w+), ([^)]+)\)", text, name).groups()
        return starts[beat] + sum(
            float(part) if part[0].isdigit() else
            float(found(rf"static let {part}: TimeInterval = ([\d.]+)", text, part)[1])
            for part in offset.split(" + "))

    return starts, moment("markFormed"), moment("handOffLanded")


START, FORMED, LANDED = read_score()
LAUNCH = START["gather"]
OPENS = START["bloom"]


def at(beat, offset=0.0):
    return START[beat] + offset


def run_times():
    """The harp's notes, closer together as the petals close in. The bloom is one step after the last."""
    shares = np.arange(len(RUN)) / len(RUN)
    return LAUNCH + (OPENS - LAUNCH) * shares ** 0.8


def seconds(n):
    return np.arange(n) / SR


def lowpass(x, hz, order=2):
    return signal.lfilter(*signal.butter(order, hz / (SR / 2)), x)


def highpass(x, hz, order=2):
    return signal.lfilter(*signal.butter(order, hz / (SR / 2), "high"), x)


def decay(x, tau):
    return x * np.exp(-seconds(len(x)) / tau)


def place(mix, x, at, gain=1.0):
    start = int(round(at * SR))
    n = min(len(x), FRAMES - start)
    mix[start:start + n] += gain * x[:n]


def reverb(x, length, bright, wet):
    n = int(length * SR)
    impulse = rng.standard_normal(n) * np.exp(-seconds(n) * 6.9 / length)
    impulse = highpass(lowpass(impulse, bright), 300)
    impulse[: int(0.012 * SR)] = 0
    impulse /= np.sqrt(np.sum(impulse ** 2))
    return (1 - wet) * x + wet * 0.5 * signal.fftconvolve(x, impulse)[: len(x)]


def swell(mix, stem, chord, end):
    """Soft piano notes played backwards, so each swells in from its start and stops at `end`."""
    for pitch, start, gain in chord:
        x = lowpass(stem("piano", pitch)[: int((end - start) * SR)], 2200)[::-1].copy()
        x[-441:] *= np.linspace(1, 0, 441)
        place(mix, x, start, gain)


def front(stem):
    mix = np.zeros(FRAMES)
    # The first petals: the piano's open fifth, barely touched.
    for offset, pitch, gain in [(0.05, 65, 0.50), (0.24, 72, 0.32), (0.46, 77, 0.24)]:
        place(mix, lowpass(decay(stem("piano", pitch), 1.1), 2800), at("drift", offset), gain)

    for time, pitch, bright, gain in zip(run_times()[-4:], RUN[-4:], [2600, 3400, 4400, 6000], [0.1, 0.2, 0.18, 0.17]):
        place(mix, lowpass(decay(stem("celesta", pitch), 0.6), bright), time, gain)
    swell(mix, stem, [(p, at("gather", 0.45), g) for p, g in [(65, 0.111), (69, 0.089), (72, 0.08)]], OPENS - 0.03)

    # The bloom: the whole chord, rolled as the petals open.
    for i, (pitch, gain) in enumerate([(60, 0.42), (65, 0.71), (69, 0.6), (72, 0.54), (77, 0.48), (81, 0.3)]):
        place(mix, lowpass(decay(stem("piano", pitch), 1.2), 3200), OPENS + i * 0.045, gain)
    for offset, pitch, gain in [(0.12, 89, 0.36), (0.36, 93, 0.22), (0.62, 96, 0.15)]:
        place(mix, decay(stem("celesta", pitch), 0.8), OPENS + offset, gain)

    # The fold draws in, and the mark is there.
    swell(mix, stem, [(p, at("fold", 0.05), g) for p, g in [(72, 0.10), (77, 0.09)]], FORMED - 0.03)
    place(mix, lowpass(decay(stem("piano", 65), 0.9), 3000), FORMED, 0.36)
    place(mix, lowpass(decay(stem("piano", 72), 0.9), 3000), FORMED + 0.02, 0.26)
    place(mix, decay(stem("celesta", 84), 0.6), FORMED, 0.20)

    place(mix, lowpass(decay(stem("piano", 77), 1.2), 3200), LANDED, 0.283)
    place(mix, decay(stem("celesta", 89), 0.8), LANDED, 0.18)
    return reverb(mix, 1.6, 4500, 0.35)


def far(stem):
    """The other stream, from across the room: mostly reverb, then clearer as it comes near."""
    distant = np.zeros(FRAMES)
    place(distant, lowpass(decay(stem("celesta", 81), 0.8), 2000), at("drift", 0.34), 0.2)
    near = np.zeros(FRAMES)
    for offset, pitch, gain in [(0.30, 81, 0.16), (0.72, 84, 0.16)]:
        place(near, lowpass(decay(stem("celesta", pitch), 0.8), 3500), at("gather", offset), gain)
    return reverb(distant, 1.8, 3500, 0.8) + reverb(near, 1.6, 4500, 0.5)


def background(stem):
    mix = np.zeros(FRAMES)
    start = LAUNCH
    for pitch, gain in [(65, 0.3), (69, 0.28), (72, 0.25)]:
        pad = stem("warm_pad", pitch)
        t = seconds(len(pad))
        envelope = np.where(t < OPENS - start, (t / (OPENS - start)) ** 2, np.exp(-(t - OPENS + start) / 0.9))
        place(mix, lowpass(pad * envelope, 2500), start, gain)
    # The harp grows brighter as it climbs, so its gains fall to keep the run a steady rise on a speaker.
    for time, pitch, gain in zip(run_times(), RUN, [0.75, 0.85, 0.9, 0.75, 0.7, 0.3, 0.42, 0.34, 0.27]):
        place(mix, decay(stem("harp", pitch), 0.9), time, gain)
    return lowpass(reverb(mix, 1.8, 5000, 0.5), 3500)


def main():
    with tempfile.TemporaryDirectory() as directory:
        directory = Path(directory)
        requests = [
            {"name": f"{name}_{pitch}", "program": program, "pitch": pitch, "velocity": velocity, "seconds": 3.6}
            for name, program, pitch, velocity in NOTES
        ]
        (directory / "notes.json").write_text(json.dumps(requests))
        subprocess.run(
            ["swift", str(Path(__file__).with_name("wave-sound-stems.swift")), str(directory / "notes.json"), str(directory)],
            check=True,
        )

        def stem(name, pitch):
            return soundfile.read(directory / f"{name}_{pitch}.wav")[0]

        mix = front(stem) + far(stem) + BACKGROUND * background(stem)
        # A phone speaker plays little below this.
        mix = highpass(mix, 320, 3)
        t = seconds(FRAMES)
        # The backwards notes begin mid-ring, so the file would open on a step.
        mix *= np.clip(t / 0.02, 0, 1) * np.clip((LENGTH - t) / TAIL, 0, 1) ** 2
        mix *= 0.5 / np.max(np.abs(mix))
        wav = directory / "arrival.wav"
        soundfile.write(wav, mix, SR, subtype="PCM_16")
        subprocess.run(
            ["ffmpeg", "-v", "error", "-y", "-i", str(wav), "-c:a", "pcm_s16le", "-ac", "1", "-ar", str(SR), str(OUTPUT)],
            check=True,
        )
    subprocess.run(["python3", str(Path(__file__).with_name("normalize-game-sounds.py")), "--write"], check=True)
    print(f"Wrote {OUTPUT.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
