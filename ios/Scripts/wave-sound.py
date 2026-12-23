# /// script
# requires-python = ">=3.12"
# dependencies = ["numpy", "scipy", "soundfile"]
# ///
"""Render GameSoundWave1.caf, the sound of the screen wave, and normalize it. See docs/features/sounds.md.

Two layers on macOS's GS SoundFont, timed to `DistortionWaveStyle.widgetDrawingSend`. In front, a
felt piano chord drawn in backwards through the pull, a beat of silence, the chord struck on the
release, and celesta notes climbing with the front. Behind it, quieter and darker, a warm pad
through the pull and a harp running up F major with the front.

The release is RELEASE seconds into the file. `PaeoniaScreenWaveHost` starts a wave with a shorter
pull that much later into the file, so the release lands on every wave's launch.

    uv run ios/Scripts/wave-sound.py
"""
import json
from pathlib import Path
import subprocess
import tempfile

import numpy as np
from scipy import signal
import soundfile

ROOT = Path(__file__).resolve().parents[2]
OUTPUT = ROOT / "ios/PaeoniaApp/Resources/GameSounds/GameSoundWave1.caf"
SR = 44100
RELEASE = 0.5  # widgetDrawingSend's anticipation
LENGTH = 2.45
FRAMES = int(LENGTH * SR)
# The front's coloured edge, as a share of the way from Send to the top of the screen, against
# seconds after the release. From DistortionWavesKit's WaveFront and waveBand on a 402 x 874 pt
# window. storyPosted's ring clears the screen about as fast.
FRONT = [(0.0, 0.0), (0.05, 0.2), (0.10, 0.45), (0.15, 0.55), (0.20, 0.65), (0.25, 0.8), (0.30, 0.92), (0.40, 1.0)]
# The background layer, about 9 dB under the front one.
BACKGROUND = 0.35

PIANO, CELESTA, HARP, WARM_PAD = 0, 8, 46, 89
NOTES = (
    [("piano_soft", PIANO, p, 45) for p in (65, 69, 72)]
    + [("piano", PIANO, p, 70) for p in (60, 65, 69, 72, 77, 81)]
    + [("celesta", CELESTA, p, 64) for p in (84, 86, 89, 91, 93, 96)]
    + [("harp", HARP, p, 72) for p in (65, 67, 69, 72, 74, 77, 79, 81, 84, 86, 89)]
    + [("warm_pad", WARM_PAD, p, 70) for p in (65, 69, 72)]
)
rng = np.random.default_rng(7)


def front_time(share):
    seconds, shares = zip(*FRONT)
    return RELEASE + float(np.interp(share, shares, seconds))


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


def front(stem):
    mix = np.zeros(FRAMES)
    # Drawn in backwards, ending 50 ms before the release, where the haptic leaves its silence too.
    for pitch, gain in [(65, 0.5), (69, 0.4), (72, 0.35)]:
        swell = lowpass(stem("piano_soft", pitch)[: int((RELEASE - 0.05) * SR)], 2200)[::-1].copy()
        swell[-441:] *= np.linspace(1, 0, 441)
        place(mix, swell, RELEASE - 0.05 - len(swell) / SR, gain)
    for i, (pitch, gain) in enumerate([(60, 0.35), (65, 0.6), (69, 0.5), (72, 0.45), (77, 0.4), (81, 0.25)]):
        place(mix, lowpass(decay(stem("piano", pitch), 1.1), 3200), RELEASE + i * 0.012, gain)
    for share, pitch, gain in zip([0.1, 0.28, 0.45, 0.62, 0.8, 1.0], [84, 86, 89, 91, 93, 96], [0.5, 0.45, 0.4, 0.33, 0.26, 0.2]):
        place(mix, decay(stem("celesta", pitch), 0.7), front_time(share), gain)
    return reverb(mix, 1.6, 4500, 0.35)


def background(stem):
    mix = np.zeros(FRAMES)
    for pitch, gain in [(65, 0.3), (69, 0.28), (72, 0.25)]:
        pad = stem("warm_pad", pitch)
        t = seconds(len(pad))
        envelope = np.clip(t / RELEASE, 0, 1) ** 2 * np.where(t < RELEASE, 1, np.exp(-(t - RELEASE) / 0.7))
        place(mix, lowpass(pad * envelope, 2500), 0, gain)
    run = [65, 67, 69, 72, 74, 77, 79, 81, 84, 86, 89]
    for i, pitch in enumerate(run):
        last = i == len(run) - 1
        place(mix, decay(stem("harp", pitch), 1.4 if last else 0.9), front_time(i / (len(run) - 1)), 0.55 - 0.02 * i)
    return lowpass(reverb(mix, 1.8, 5000, 0.5), 3500)


def main():
    with tempfile.TemporaryDirectory() as directory:
        directory = Path(directory)
        requests = [
            {"name": f"{name}_{pitch}", "program": program, "pitch": pitch, "velocity": velocity, "seconds": 3.0}
            for name, program, pitch, velocity in NOTES
        ]
        (directory / "notes.json").write_text(json.dumps(requests))
        subprocess.run(
            ["swift", str(Path(__file__).with_name("wave-sound-stems.swift")), str(directory / "notes.json"), str(directory)],
            check=True,
        )

        def stem(name, pitch):
            return soundfile.read(directory / f"{name}_{pitch}.wav")[0]

        mix = front(stem) + BACKGROUND * background(stem)
        # A phone speaker plays little below this.
        mix = highpass(mix, 320, 3)
        t = seconds(FRAMES)
        mix *= np.clip((LENGTH - t) / 0.35, 0, 1) ** 2
        mix *= 0.5 / np.max(np.abs(mix))
        wav = directory / "wave.wav"
        soundfile.write(wav, mix, SR, subtype="PCM_16")
        subprocess.run(
            ["ffmpeg", "-v", "error", "-y", "-i", str(wav), "-c:a", "pcm_s16le", "-ac", "1", "-ar", str(SR), str(OUTPUT)],
            check=True,
        )
    subprocess.run(["python3", str(Path(__file__).with_name("normalize-game-sounds.py")), "--write"], check=True)
    print(f"Wrote {OUTPUT.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
