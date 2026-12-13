#!/usr/bin/env python3
"""Normalize and check the bundled GameSound and CallSound CAFs. See docs/features/sounds.md."""
import argparse
from array import array
from concurrent.futures import ThreadPoolExecutor
from contextlib import nullcontext
from itertools import accumulate
import json
import math
from operator import sub
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
from typing import Callable, NamedTuple

ROOT = Path(__file__).resolve().parents[2]
RESOURCES = ROOT / "ios/PaeoniaApp/Resources"
INVENTORY = Path(__file__).with_name("game-sounds-inventory.json")
LOUDNESS_TOLERANCE = 0.5
# An iPhone speaker plays little below about 600 Hz, so a 4th-order high-pass drops what it can't
# play, and a presence bell at 3 kHz follows the ear's sensitivity. It runs in double, because in
# the file's s16 the bell clips a hot sound and under-reads it.
SPEAKER_BAND = "aformat=sample_fmts=dbl,highpass=f=600:poles=2,highpass=f=600:poles=2,equalizer=f=3000:t=o:w=2:g=6"
# The loudest 10 ms is the window that fits both of the developer's comparisons of Tick against
# Win by ear. LUFS averages a 20 ms click over 400 ms and ranks the two the wrong way round.
SPEAKER_WINDOW = 441
# Files with their own loudness. The ring is the partner's ringtone and has to carry across a
# room. The ringback repeats for as long as the call rings, and at -18 it was still too loud.
FILE_LOUDNESS = {"CallSoundRing.caf": -12.0, "CallSoundRingback.caf": -26.0}


def run(*args):
    return subprocess.run(args, check=True, capture_output=True, text=True).stdout


def true_peak(path, ffmpeg_stderr):
    peak = re.search(r"Peak:\s*([-\w.]+) dBFS", ffmpeg_stderr.rsplit("Summary:", 1)[-1])
    if not peak or not math.isfinite(float(peak[1])):
        raise ValueError(f"{path.name}: FFmpeg did not return a true peak")
    return float(peak[1])


# An ALAC packet can end before its nominal length. FFmpeg otherwise cuts the
# CAF remainder off that short packet a second time.
DECODE = ("-flags2", "+skip_manual", "-i")


def speaker_loudness(path):
    """The loudest 10 ms on a phone speaker in dB, and the true peak in dBTP."""
    result = subprocess.run([
        "ffmpeg", "-hide_banner", "-nostats", *DECODE, str(path), "-filter_complex",
        f"[0:a]asplit[meter][speaker];[meter]ebur128=peak=true[metered];[metered]anullsink;"
        f"[speaker]{SPEAKER_BAND},aformat=sample_fmts=flt:sample_rates=44100:channel_layouts=mono[out]",
        "-map", "[out]", "-f", "f32le", "-",
    ], check=True, capture_output=True)
    samples = array("f")
    samples.frombytes(result.stdout + bytes(4 * SPEAKER_WINDOW))
    energy = list(accumulate((sample * sample for sample in samples), initial=0.0))
    loudest = max(map(sub, energy[SPEAKER_WINDOW:], energy)) / SPEAKER_WINDOW
    if loudest <= 0:
        raise ValueError(f"{path.name}: silence or invalid audio")
    return 10 * math.log10(loudest), true_peak(path, result.stderr.decode())


def integrated_loudness(path):
    """R128 integrated loudness in LUFS, and the true peak in dBTP."""
    # R128 needs a 400 ms block. Padding is measurement-only; the CAF keeps its duration.
    stderr = subprocess.run([
        "ffmpeg", "-hide_banner", "-nostats", *DECODE, str(path), "-af",
        "apad=whole_dur=0.4,ebur128=peak=true", "-f", "null", "-",
    ], check=True, capture_output=True, text=True).stderr
    loudness = re.search(r"I:\s*([-\w.]+) LUFS", stderr.rsplit("Summary:", 1)[-1])
    if not loudness or not math.isfinite(float(loudness[1])):
        raise ValueError(f"{path.name}: silence or invalid audio")
    return float(loudness[1]), true_peak(path, stderr)


class Library(NamedTuple):
    folder: Path
    enum: Path
    prefix: str
    channels: int
    measure: Callable[[Path], tuple[float, float]]
    unit: str
    target: float
    ceiling: float
    # Without a limiter, a sound that peaks at the ceiling short of the target stays quieter.
    limiter: bool


LIBRARIES = {
    # Game sounds play on the speaker, so they are leveled as it plays them. No sound is exempt and
    # none is limited, because limiting flattened the struck clicks. A click that can't reach the
    # target peaks at the ceiling instead, so it can never out-shout a payoff.
    "game": Library(RESOURCES / "GameSounds", ROOT / "ios/PaeoniaApp/Features/Games/Shared/Sound/GameSound.swift",
                    "GameSound", 1, speaker_loudness, "dB", -17.0, -3.0, limiter=False),
    # Call sounds play through the earpiece, AirPods or a car as often as the speaker, and each was
    # set by ear in LUFS. They are stereo with the same sound on both channels, because
    # `AVAudioPlayer` sends a mono file to the first output channel only, which on an iPhone held
    # upright is the earpiece.
    "call": Library(RESOURCES / "CallSounds", ROOT / "ios/PaeoniaApp/Services/Calls/CallSound.swift",
                    "CallSound", 2, integrated_loudness, "LUFS", -22.0, -1.0, limiter=True),
}


def bundled_codec(path):
    # The system call UI and System Sound Services play the ringtone directly.
    return "pcm_s16le" if path.name == "CallSoundRing.caf" else "alac"


def probe(library, path, *, allow_pcm=False):
    info = json.loads(run("ffprobe", "-v", "error", "-show_streams", "-of", "json", str(path)))
    streams = info["streams"]
    if len(streams) != 1:
        raise ValueError(f"{path.name}: expected one audio stream")
    stream = streams[0]
    codec = stream["codec_name"]
    if stream["sample_rate"] != "44100" or stream["channels"] != library.channels:
        raise ValueError(f"{path.name}: expected {library.channels}-channel 44.1 kHz audio")
    expected = bundled_codec(path)
    if codec != expected and not (allow_pcm and codec == "pcm_s16le"):
        raise ValueError(f"{path.name}: expected {expected}, got {codec}")
    if codec == "alac" and stream["sample_fmt"] != "s16p":
        raise ValueError(f"{path.name}: expected 16-bit Apple Lossless")
    return stream["duration_ts"], codec


def target(library, path):
    return FILE_LOUDNESS.get(path.name, library.target)


def conforms(library, path, loudness, peak):
    goal = target(library, path)
    if peak > library.ceiling:
        return False
    if abs(loudness - goal) <= LOUDNESS_TOLERANCE:
        return True
    return (not library.limiter and loudness < goal - LOUDNESS_TOLERANCE
            and peak >= library.ceiling - LOUDNESS_TOLERANCE)


def render(library, source, destination, filters, frames):
    codec = bundled_codec(destination)
    sample_format = "s16p" if codec == "alac" else "s16"
    run("ffmpeg", "-v", "error", "-y", *DECODE, str(source), "-af", filters,
        "-ar", "44100", "-ac", str(library.channels), "-c:a", codec,
        "-sample_fmt", sample_format, str(destination))
    if probe(library, destination)[0] != frames:
        raise ValueError(f"{source.name}: normalization changed its frame count")
    return library.measure(destination)


def normalize(library, source, destination, frames):
    goal, ceiling = target(library, source), library.ceiling
    loudness, peak = library.measure(source)
    if not library.limiter:
        gain = min(goal - loudness, ceiling - LOUDNESS_TOLERANCE / 2 - peak)
        actual, actual_peak = render(library, source, destination, f"volume={gain}dB", frames)
        if conforms(library, source, actual, actual_peak):
            return actual, actual_peak
        raise ValueError(f"{source.name}: {gain:+.1f} dB gave {actual:.1f} {library.unit}, {actual_peak:.1f} dBTP")
    # Oversampling and a small margin keep the resampled, quantized CAF below the ceiling.
    limit = 10 ** ((ceiling - 0.5) / 20)
    gain = goal - loudness
    previous = None
    for _ in range(12):
        filters = f"volume={gain}dB"
        if peak + gain > ceiling:
            filters += (f",aresample=192000,alimiter=limit={limit}:level=false:latency=true"
                        ":attack=5:release=50,aresample=44100")
        actual, actual_peak = render(library, source, destination, filters, frames)
        if conforms(library, source, actual, actual_peak):
            return actual, actual_peak
        # Once the limiter holds the peak, a decibel of gain adds far less than a decibel of
        # loudness. Scale the step by the measured slope so the sound still reaches the target.
        step = goal - actual
        if previous and actual != previous[1]:
            step *= min(max((gain - previous[0]) / (actual - previous[1]), 1), 10)
        previous = gain, actual
        gain += step
        if abs(gain) > 40:
            break
    raise ValueError(f"{source.name}: could not meet loudness and peak limits")


def expected_files(library_name):
    library = LIBRARIES[library_name]
    names = set(re.findall(r'case \w+ = "(\w+)"', library.enum.read_text()))
    if not names:
        raise ValueError(f"{library.enum.name}: no sound cases")
    if library_name == "call":
        return names, {f"{library.prefix}{name}.caf" for name in names}
    counts = json.loads(INVENTORY.read_text())
    if not isinstance(counts, dict) or set(counts) != names:
        raise ValueError("game-sounds-inventory.json must list every GameSound case exactly once")
    if any(type(count) is not int or count < 1 for count in counts.values()):
        raise ValueError("Game sound variant counts must be positive integers")
    return names, {f"{library.prefix}{name}{variant}.caf"
                   for name, count in counts.items() for variant in range(1, count + 1)}


def inventory(library_name, directory, only):
    library = LIBRARIES[library_name]
    names, expected = expected_files(library_name)
    paths = sorted(directory.glob(f"{library.prefix}*.caf"))
    actual = {path.name for path in paths}
    suffix = "" if library_name == "call" else "([1-9][0-9]*)"
    for path in paths:
        match = re.fullmatch(f"{library.prefix}(.+?){suffix}\\.caf", path.name)
        if not match or match[1] not in names:
            raise ValueError(f"{path.name}: no matching case in {library.enum.name}")
    if actual - expected:
        raise ValueError("Unexpected files: " + ", ".join(sorted(actual - expected)))
    if only:
        selected = set(only)
        if selected - actual:
            raise ValueError("--only names a missing CAF")
        paths = [path for path in paths if path.name in selected]
    elif expected - actual:
        raise ValueError("Missing files: " + ", ".join(sorted(expected - actual)))
    if not paths:
        raise ValueError(f"No {library_name} sound CAFs found")
    return paths


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--check", action="store_true")
    mode.add_argument("--write", action="store_true")
    parser.add_argument("--library", choices=sorted(LIBRARIES), help="Only this library. Default: all")
    parser.add_argument("--directory", type=Path, help="The library's folder, for generated outputs")
    parser.add_argument("--only", nargs="+", help="Normalize only these generated CAF filenames")
    args = parser.parse_args()
    if args.only and not args.write:
        parser.error("--only is for generation, not the complete-library check")
    if (args.directory or args.only) and not args.library:
        parser.error("--directory and --only need --library")
    for tool in ["ffmpeg", "ffprobe"]:
        if not shutil.which(tool):
            parser.error(f"{tool} is required")
    libraries = [args.library] if args.library else sorted(LIBRARIES)
    for library_name in libraries:
        directory = args.directory or LIBRARIES[library_name].folder
        status = process(library_name, directory, inventory(library_name, directory, args.only), args.write)
        if status:
            return status
    return 0


def process(library_name, directory, paths, write):
    library = LIBRARIES[library_name]
    errors, results, replacements = [], [], []
    # Stage every result before replacing any original. Invalid input leaves the library intact.
    staging = tempfile.TemporaryDirectory(prefix="game-audio-", dir=directory) if write else nullcontext()
    with staging as scratch:
        def settle(path):
            frames, codec = probe(library, path, allow_pcm=write)
            loudness, peak = library.measure(path)
            if not write:
                return path, loudness, peak, None
            staged = Path(scratch) / path.name
            if not conforms(library, path, loudness, peak):
                return path, *normalize(library, path, staged, frames), staged
            if codec != bundled_codec(path):
                return path, *render(library, path, staged, "anull", frames), staged
            return path, loudness, peak, None

        # Each file waits on FFmpeg, so threads overlap them.
        with ThreadPoolExecutor() as pool:
            for path, loudness, peak, staged in pool.map(settle, paths):
                if staged:
                    replacements.append((staged, path))
                results.append((path, loudness))
                if not conforms(library, path, loudness, peak):
                    errors.append(f"{path.name}: {loudness:.1f} {library.unit}, {peak:.1f} dBTP")
        if errors:
            print("\n".join(errors), file=sys.stderr)
            print("Run ios/Scripts/normalize-game-sounds.py --write", file=sys.stderr)
            return 1
        for staged, path in replacements:
            staged.chmod(path.stat().st_mode)
            os.replace(staged, path)
    values = [loudness for _, loudness in results]
    short = [f"{path.name} by {target(library, path) - loudness:.1f}" for path, loudness in results
             if loudness < target(library, path) - LOUDNESS_TOLERANCE]
    print(f"{len(paths)} {library_name} sounds checked, {len(replacements)} normalized; "
          f"{min(values):.1f} to {max(values):.1f} {library.unit}, true peaks <= {library.ceiling:.1f} dBTP"
          + (f"; short of the target at the ceiling: {', '.join(short)}" if short else ""))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (ValueError, subprocess.CalledProcessError, OSError) as error:
        print(str(error), file=sys.stderr)
        if isinstance(error, subprocess.CalledProcessError):
            print(error.stderr, file=sys.stderr)
        sys.exit(1)
