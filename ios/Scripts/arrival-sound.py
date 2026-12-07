# /// script
# requires-python = ">=3.12"
# dependencies = ["numpy", "scipy", "soundfile"]
# ///
"""Render GameSoundArrival1.caf, the score of the paywall arrival, and normalize it. See docs/game-audio.md.

Two halves, two voices, on the same GS instruments and room as `wave-sound.py`. The near half is
the felt piano and, alone, plays an open fifth. The far half is the celesta and brings the third.
The full F major chord sounds for the first time when they dock. A warm pad and a harp run sit
behind, through the approach.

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
LENGTH = 5.2
FRAMES = int(LENGTH * SR)
TAIL = 0.5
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
    notice = float(found(r"static let notice: TimeInterval = ([\d.]+)", text, "notice")[1])
    landed = found(r"static let handOffLanded = time\(\.(\w+), ([\d.]+)\)", text, "handOffLanded")
    impact = found(r"case \.impact: bezier\(([\d., ]+)\)", text, "the impact curve")[1]
    radius = found(r"static let left = Half\(\s*radius: ArrivalTrack\((.*?)\),\s*turn:", text, "the near half's radius")[1]
    keys = re.findall(r"\.at\(\.(\w+), ([\d.]+), [\d.]+, \.\w+\)", radius)
    if len(keys) < 2 or keys[-1][0] != "dock":
        sys.exit(f"{SCORE.name}: the near half's radius no longer ends at the dock. Update arrival-sound.py's parser.")
    # The key before the dock is where the near half sets off.
    launch = starts[keys[-2][0]] + float(keys[-2][1])
    return starts, notice, starts[landed[1]] + float(landed[2]), launch, [float(v) for v in impact.split(",")]


START, NOTICE, LANDED, LAUNCH, IMPACT = read_score()
CONTACT = START["dock"]
GAP = CONTACT - 0.05


def at(beat, offset=0.0):
    return START[beat] + offset


def run_times():
    """Where the near half's remaining distance to the dock crosses equal shares, on its impact curve.

    The contact is the last share, so the run's notes all land before it.
    """
    x1, y1, x2, y2 = IMPACT
    s = np.linspace(0, 1, 100_001)
    x = 3 * (1 - s) ** 2 * s * x1 + 3 * (1 - s) * s ** 2 * x2 + s ** 3
    y = 3 * (1 - s) ** 2 * s * y1 + 3 * (1 - s) * s ** 2 * y2 + s ** 3
    shares = np.arange(len(RUN)) / len(RUN)
    return LAUNCH + (CONTACT - LAUNCH) * np.interp(shares, y, x)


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
    swell(mix, stem, [(72, 0, 0.155), (77, 0, 0.133)], at("oneHalf") - 0.02)

    for offset, pitch, gain in [(0, 65, 0.707), (0.08, 72, 0.424), (0.22, 77, 0.354)]:
        place(mix, lowpass(decay(stem("piano", pitch), 1.1), 3000), at("oneHalf", offset), gain)
    place(mix, decay(stem("celesta", 89), 0.7), at("oneHalf", 0.22), 0.14)

    place(mix, lowpass(decay(stem("piano", 72), 0.9), 2800), at("otherHalf", NOTICE), 0.222)

    for time, pitch, bright, gain in zip(run_times()[-4:], RUN[-4:], [2600, 3400, 4400, 6000], [0.1, 0.21, 0.24, 0.27]):
        place(mix, lowpass(decay(stem("celesta", pitch), 0.6), bright), time, gain)
    swell(mix, stem, [(p, at("comingTogether"), g) for p, g in [(65, 0.111), (69, 0.089), (72, 0.08)]], GAP)

    for i, (pitch, gain) in enumerate([(60, 0.35), (65, 0.6), (69, 0.5), (72, 0.45), (77, 0.4), (81, 0.25)]):
        place(mix, lowpass(decay(stem("piano", pitch), 1.1), 3200), CONTACT + i * 0.012, gain)
    for offset, pitch, gain in [(0, 89, 0.4), (0.08, 93, 0.22), (0.16, 96, 0.15)]:
        place(mix, decay(stem("celesta", pitch), 0.7), CONTACT + offset, gain)

    place(mix, decay(stem("celesta", 84), 0.6), at("handOff"), 0.16)
    place(mix, lowpass(decay(stem("piano", 77), 1.2), 3200), LANDED, 0.283)
    place(mix, decay(stem("celesta", 89), 0.8), LANDED, 0.18)
    return reverb(mix, 1.6, 4500, 0.35)


def far(stem):
    """The far half before it comes closer: mostly room, then a clearer glow when it answers."""
    distant = np.zeros(FRAMES)
    place(distant, lowpass(decay(stem("celesta", 81), 0.8), 2000), at("otherHalf", 0.02), 0.2)
    glow = np.zeros(FRAMES)
    for pitch, gain in [(81, 0.19), (84, 0.15)]:
        place(glow, lowpass(decay(stem("celesta", pitch), 0.8), 3500), at("otherHalf", NOTICE + 0.22), gain)
    return reverb(distant, 1.8, 3500, 0.8) + reverb(glow, 1.6, 4500, 0.5)


def background(stem):
    mix = np.zeros(FRAMES)
    start = at("comingTogether")
    for pitch, gain in [(65, 0.3), (69, 0.28), (72, 0.25)]:
        pad = stem("warm_pad", pitch)
        t = seconds(len(pad))
        envelope = np.where(t < CONTACT - start, (t / (CONTACT - start)) ** 2, np.exp(-(t - CONTACT + start) / 0.9))
        place(mix, lowpass(pad * envelope, 2500), start, gain)
    # The harp grows brighter as it climbs, so its gains fall to keep the run a steady rise on a speaker.
    for time, pitch, gain in zip(run_times(), RUN, [0.75, 0.85, 0.9, 0.75, 0.7, 0.3, 0.42, 0.38, 0.32]):
        place(mix, decay(stem("harp", pitch), 0.9), time, gain)
    return lowpass(reverb(mix, 1.8, 5000, 0.5), 3500)


def gap(t):
    """Everything falls away from GAP until the contact, so the hit lands on a beat of near silence."""
    fall = np.clip((t - GAP) / 0.015, 0, 1)
    rise = np.clip((t - CONTACT + 0.003) / 0.003, 0, 1)
    return 1 - 0.88 * (fall - rise) ** 2 * (3 - 2 * (fall - rise))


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
        mix *= gap(t) * np.clip(t / 0.02, 0, 1) * np.clip((LENGTH - t) / TAIL, 0, 1) ** 2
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
