# /// script
# requires-python = ">=3.12"
# dependencies = ["numpy", "scipy"]
# ///
"""Render the game sounds in the detent profile, normalize them and install them. See docs/game-audio.md.

Struck sounds are a contact pulse ringing two-pole resonators tuned in F, with a few early
reflections and a short dark room. Fold, Page, Slide and three Piccante recordings are the earlier
recordings moved toward the same tone, and Heartbeat layers the earlier recording with a struck
body. Those sources are read from SOURCE_COMMIT, because this script replaces the files in Resources.

    uv run ios/Scripts/detent-sounds.py
    uv run ios/Scripts/detent-sounds.py --output /tmp/detent-check
"""
import argparse
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

import numpy as np
from scipy.io import wavfile
from scipy.signal import butter, find_peaks, lfilter, sosfilt, sosfiltfilt

ROOT = Path(__file__).resolve().parents[2]
SOUNDS = "ios/PaeoniaApp/Resources/GameSounds"
SOURCE_COMMIT = "c2a2d544e0972202464ab715683b2b428d9df1cc"
SR = 44100
F4, A4, F5, A5, C6, F6 = 349.23, 440.0, 698.46, 880.0, 1046.5, 1396.91


def samples(seconds):
    return int(SR * seconds)


def strike(n, seed, contact_ms, hardness, at=0.0, gain=1.0):
    """A half-sine contact pulse with a little rough surface noise, starting `at` seconds in."""
    rng = np.random.default_rng(seed)
    k = max(2, int(SR * contact_ms / 1000))
    hit = rng.standard_normal(k * 3) * np.exp(-np.arange(k * 3) / k) * hardness * 0.25
    hit[:k] += np.sin(np.linspace(0, np.pi, k)) ** 1.5
    x = np.zeros(n)
    i = samples(at)
    m = min(len(hit), n - i)
    x[i:i + m] = hit[:m] * gain
    return x


def bank(x, modes):
    """Two-pole resonators, each (Hz, seconds to fall 60 dB, gain)."""
    out = np.zeros_like(x)
    for freq, decay, gain in modes:
        r = np.exp(-6.9078 / (decay * SR))
        w = 2 * np.pi * freq / SR
        out += lfilter([(1 - r * r) * np.sin(w)], [1, -2 * r * np.cos(w), r * r], x) * gain
    return out


def detent_modes(freq, decay=0.028):
    return [(freq, decay, 1.0), (freq * 1.004, decay * 0.86, 0.5),
            (freq * 2.41, decay * 0.43, 0.45), (freq * 3.73, decay * 0.25, 0.25)]


def early(x, amount):
    out = x.copy()
    for ms, gain in [(2.7, 0.28), (4.9, 0.2), (8.3, 0.13), (12.1, 0.08)]:
        d = samples(ms / 1000)
        out[d:] += x[:-d] * gain * amount
    return out


def air(n, seed, level):
    """A quiet dark noise tail, so a sound ends in a room instead of on a pure tone."""
    tail = np.random.default_rng(seed + 100).standard_normal(n) * np.exp(-6.9 * np.arange(n) / (0.06 * SR))
    return sosfilt(butter(2, 2200, fs=SR, output="sos"), tail) * level


def noise_band(n, seed, low, high, envelope):
    noise = np.random.default_rng(seed + 200).standard_normal(n)
    return sosfilt(butter(2, [low, high], btype="band", fs=SR, output="sos"), noise) * envelope


def finish(x, highpass=320, lowpass=9000, fade_ms=6):
    """Phone speakers play little below about 600 Hz, so nothing under 320 Hz is kept."""
    x = sosfilt(butter(2, highpass, btype="high", fs=SR, output="sos"), x)
    x = sosfilt(butter(2, lowpass, fs=SR, output="sos"), x)
    f = samples(fade_ms / 1000)
    x[-f:] *= np.linspace(1, 0, f) ** 2
    x -= x.mean()
    return x / np.max(np.abs(x)) * 0.7


def struck(seconds, seed, contact_ms, hardness, modes, room=0.6, hits=None):
    """`hits` lists extra (seconds, gain) contacts, such as a die's bounces."""
    n = samples(seconds)
    exc = strike(n, seed, contact_ms, hardness)
    for k, (at, gain) in enumerate(hits or []):
        exc += strike(n, seed + 10 * (k + 1), contact_ms, hardness, at=at, gain=gain)
    x = early(bank(exc, modes), room)
    return finish(x + air(n, seed, 0.012 * np.max(np.abs(x))))


def shelf(x, freq, gain_db, q=0.707):
    """RBJ high shelf."""
    a = 10 ** (gain_db / 40)
    w = 2 * np.pi * freq / SR
    cw, s = np.cos(w), 2 * np.sqrt(a) * np.sin(w) / (2 * q)
    b = [a * ((a + 1) + (a - 1) * cw + s), -2 * a * ((a - 1) + (a + 1) * cw), a * ((a + 1) + (a - 1) * cw - s)]
    d = [(a + 1) - (a - 1) * cw + s, 2 * ((a - 1) - (a + 1) * cw), (a + 1) - (a - 1) * cw - s]
    return lfilter(np.array(b) / d[0], np.array(d) / d[0], x)


def retone(x, shelf_hz, shelf_db, lowpass, soften):
    """Move a recording toward the profile: no rumble, a darker top, rounder edges, the same room.
    Darker than this and paper stopped sounding like paper."""
    x = sosfilt(butter(2, 320, btype="high", fs=SR, output="sos"), x)
    x = sosfilt(butter(2, lowpass, fs=SR, output="sos"), shelf(x, shelf_hz, shelf_db))
    k = samples(0.0015)
    window = np.hanning(2 * k + 1)
    x = x * (1 - soften) + np.convolve(x, window / window.sum(), mode="same") * soften
    x = early(x, 0.5)
    f = samples(0.008)
    x[-f:] *= np.linspace(1, 0, f) ** 2
    x[:16] *= np.linspace(0, 1, 16)
    x -= x.mean()
    return x / np.max(np.abs(x)) * 0.7


def attacks(x):
    """Where each beat's energy rises fastest."""
    envelope = sosfiltfilt(butter(2, 150, fs=SR, output="sos"), np.abs(x))
    rise = np.diff(envelope, prepend=0)
    peaks, _ = find_peaks(rise, height=0.25 * rise.max(), distance=samples(0.12))
    return peaks, rise[peaks] / rise.max()


def heartbeat(recording, seed):
    """The recording's low lub-dub, with a muted A4 body that a phone speaker plays. The body is
    struck at the recording's beats, then shifted so both layers' attacks line up."""
    n = len(recording)
    beats, strength = attacks(recording)
    exc = sum(strike(n, seed + k, 1.1, 0.0, at=b / SR, gain=g) for k, (b, g) in enumerate(zip(beats, strength)))
    body = bank(exc, [(A4, 0.07, 1.0), (A4 * 2, 0.045, 0.7), (A4 * 3, 0.02, 0.25)])
    body_beats, _ = attacks(body)
    if len(body_beats) != len(beats):
        raise ValueError("heartbeat: the body's beats do not match the recording's")
    body = np.roll(body, int(np.round(np.mean(beats - body_beats))))
    x = recording / np.max(np.abs(recording)) + early(body, 0.4) / np.max(np.abs(body)) * 0.6
    f = samples(0.02)
    x[-f:] *= np.linspace(1, 0, f) ** 2
    return x / np.max(np.abs(x)) * 0.7


def source(name):
    data = subprocess.run(["git", "-C", str(ROOT), "show", f"{SOURCE_COMMIT}:{SOUNDS}/{name}.caf"],
                          check=True, capture_output=True).stdout
    decoded = subprocess.run(["ffmpeg", "-v", "error", "-i", "pipe:0", "-f", "f32le", "-ac", "1", "-ar", str(SR), "-"],
                             input=data, check=True, capture_output=True).stdout
    return np.frombuffer(decoded, dtype=np.float32).astype(np.float64)


def sounds():
    out = {"Tick1": struck(0.12, 1, 0.7, 0.6, detent_modes(F6) + [(4900, 0.004, 0.2)])}

    # A woodier, lower detent. The takes vary the strike, not the pitch.
    for i, j in enumerate([1.0, 0.92, 1.08, 0.97]):
        out[f"Tap{i + 1}"] = struck(0.12, 10 + i, 0.9 * j, 0.45, [
            (C6, 0.034 * j, 1.0), (C6 * 1.004, 0.03, 0.45), (C6 * 2.76, 0.012, 0.32 * j),
            (C6 * 4.1, 0.006, 0.14), (F5, 0.02, 0.25)])

    # A felt tip touching the board, then a short dark stroke.
    n = samples(0.2)
    stroke = np.zeros(n)
    stroke[samples(0.004):samples(0.004) + samples(0.07)] = np.sin(np.linspace(0, np.pi, samples(0.07))) ** 2
    touch = early(bank(strike(n, 20, 1.2, 0.3), detent_modes(A5, 0.03)), 0.6)
    out["Mark1"] = finish(touch / np.max(np.abs(touch)) + noise_band(n, 20, 700, 1800, stroke) * 0.4 + air(n, 20, 0.01))

    for i in range(2):
        out[f"LudoStep{i + 1}"] = struck(0.11, 60 + i, 1.0, 0.4, [
            (C6 * [1.0, 1.003][i], 0.022, 1.0), (C6 * 2.76, 0.008, 0.3), (F5, 0.026, 0.55)], room=0.5)

    # The die is small and hard, so its own modes are high and not tuned; the board under it is in F.
    # Each take lands on a different face: (contact ms, hardness, die size, board F5 and A5, bounces).
    knocks = [(0.5, 0.7, 1.00, 0.9, 0.6, []),
              (0.4, 0.85, 1.07, 0.6, 0.9, [(0.014, 0.3)]),
              (0.7, 0.55, 0.94, 1.0, 0.4, []),
              (0.45, 0.75, 1.12, 0.7, 0.7, [(0.009, 0.2)])]
    for i, (contact, hard, size, f5, a5, hits) in enumerate(knocks):
        out[f"LudoDieKnock{i + 1}"] = struck(0.16, 70 + i, contact, hard, [
            (F5, 0.04, f5), (A5, 0.03, a5), (3150 * size, 0.008, 0.35),
            (4400 * size, 0.005, 0.2), (2009 * size, 0.012, 0.3)], hits=hits)

    # The die rocking to rest: quicker, softer knocks after the first.
    settles = [(1.00, [(0.05, 0.45), (0.085, 0.2)]),
               (1.06, [(0.038, 0.6), (0.07, 0.3), (0.092, 0.12)]),
               (0.95, [(0.062, 0.35), (0.1, 0.15)])]
    for i, (size, hits) in enumerate(settles):
        out[f"LudoDieSettle{i + 1}"] = struck(0.24, 80 + 3 * i, 0.6, 0.6, [
            (F5, 0.035, 0.9), (A5, 0.025, 0.6), (3150 * size, 0.006, 0.25), (2009 * size, 0.01, 0.25)],
            room=0.5, hits=hits)

    for i in range(1, 4):
        out[f"Heartbeat{i}"] = heartbeat(source(f"GameSoundHeartbeat{i}"), 40 + 10 * i)

    retones = {"Fold": (8, 2600, -8, 7000, 0.4), "Page": (4, 3200, -6, 8500, 0.2),
               "Slide": (1, 2600, -9, 7000, 0.25), "PiccanteBite": (5, 2200, -12, 6000, 0.5),
               "PiccanteLift": (1, 2400, -10, 6500, 0.4), "PiccanteSniff": (1, 2600, -7, 7000, 0.3)}
    for name, (count, *settings) in retones.items():
        for i in range(1, count + 1):
            out[f"{name}{i}"] = retone(source(f"GameSound{name}{i}"), *settings)
    return out


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--output", type=Path, help="Write here instead of Resources")
    args = parser.parse_args()
    destination = args.output or ROOT / SOUNDS
    destination.mkdir(parents=True, exist_ok=True)
    rendered = sounds()
    with tempfile.TemporaryDirectory(prefix="detent-sounds-") as scratch:
        names = []
        for name, x in rendered.items():
            wav, caf = Path(scratch) / f"{name}.wav", f"GameSound{name}.caf"
            wavfile.write(wav, SR, x.astype(np.float32))
            subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", str(wav), "-ac", "1", "-ar", str(SR),
                            "-c:a", "pcm_s16le", str(Path(scratch) / caf)], check=True)
            names.append(caf)
        subprocess.run([sys.executable, str(ROOT / "ios/Scripts/normalize-game-sounds.py"), "--write",
                        "--library", "game", "--directory", scratch, "--only", *names], check=True)
        for caf in names:
            shutil.copyfile(Path(scratch) / caf, destination / caf)
    print(f"{len(names)} sounds written to {destination}")


if __name__ == "__main__":
    main()
