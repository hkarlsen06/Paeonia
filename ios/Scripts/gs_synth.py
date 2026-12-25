"""The synth helpers, stem render and file write that `wave-sound.py` and `arrival-sound.py` share."""
import json
from pathlib import Path
import subprocess
import tempfile

import numpy as np
from scipy import signal
import soundfile

ROOT = Path(__file__).resolve().parents[2]
SR = 44100
rng = np.random.default_rng(7)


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
    n = min(len(x), len(mix) - start)
    mix[start:start + n] += gain * x[:n]


def reverb(x, length, bright, wet):
    n = int(length * SR)
    impulse = rng.standard_normal(n) * np.exp(-seconds(n) * 6.9 / length)
    impulse = highpass(lowpass(impulse, bright), 300)
    impulse[: int(0.012 * SR)] = 0
    impulse /= np.sqrt(np.sum(impulse ** 2))
    return (1 - wet) * x + wet * 0.5 * signal.fftconvolve(x, impulse)[: len(x)]


def render(notes, note_seconds, compose, output):
    """Renders each note to a stem, writes compose(stem) to `output` and normalizes it."""
    with tempfile.TemporaryDirectory() as directory:
        directory = Path(directory)
        requests = [
            {"name": f"{name}_{pitch}", "program": program, "pitch": pitch, "velocity": velocity, "seconds": note_seconds}
            for name, program, pitch, velocity in notes
        ]
        (directory / "notes.json").write_text(json.dumps(requests))
        subprocess.run(
            ["swift", str(Path(__file__).with_name("wave-sound-stems.swift")), str(directory / "notes.json"), str(directory)],
            check=True,
        )

        def stem(name, pitch):
            return soundfile.read(directory / f"{name}_{pitch}.wav")[0]

        wav = directory / "mix.wav"
        soundfile.write(wav, compose(stem), SR, subtype="PCM_16")
        subprocess.run(
            ["ffmpeg", "-v", "error", "-y", "-i", str(wav), "-c:a", "pcm_s16le", "-ac", "1", "-ar", str(SR), str(output)],
            check=True,
        )
    subprocess.run(["python3", str(Path(__file__).with_name("normalize-game-sounds.py")), "--write"], check=True)
    print(f"Wrote {output.relative_to(ROOT)}")
