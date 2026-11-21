#!/usr/bin/env python3
"""Make every bundled app sound with earshot from ios/Scripts/app-sounds.json. See docs/game-audio.md.

Each library in the spec becomes one `earshot make --spec` call, so its sounds share one theme and
one level. The renders are converted to the app's CAF format and cut or padded to a `length` where
the app needs an exact one. Game and call sounds go through normalize-game-sounds.py, which owns
their loudness, before anything replaces the files in Resources.
"""
import argparse
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
RESOURCES = ROOT / "ios/PaeoniaApp/Resources"
SPEC = Path(__file__).with_name("app-sounds.json")
INVENTORY = Path(__file__).with_name("game-sounds-inventory.json")
NORMALIZER = Path(__file__).with_name("normalize-game-sounds.py")
# Libraries the normalizer checks. Pairing cues get their level from earshot's `lufs`.
NORMALIZED = {"game", "call"}
# Keys this script reads. The rest of an entry goes to earshot as it is.
APP_KEYS = {"length", "align"}
FADE_OUT = 0.04


def run(*args):
    return subprocess.run(args, check=True, capture_output=True, text=True).stdout


def duration(path):
    return float(run("ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", str(path)))


def convert(source, destination, channels, length=None, align="start"):
    """Writes 44.1 kHz 16-bit PCM CAF. With `length`, pads with silence or cuts to it. `align`
    "end" pads before the sound, for a cue whose last moment must land on a beat."""
    filters = []
    if length:
        actual = duration(source)
        if align == "end" and actual > length:
            raise ValueError(f"{destination.name}: {actual:.2f} s is longer than its length; shorten its dur")
        if align == "end":
            filters.append(f"adelay={round((length - actual) * 1000)}:all=1")
        elif actual > length:
            filters.append(f"afade=t=out:st={length - FADE_OUT}:d={FADE_OUT}")
        filters.append(f"apad=whole_dur={length},atrim=end={length}")
    run("ffmpeg", "-v", "error", "-y", "-i", str(source), *(["-af", ",".join(filters)] if filters else []),
        "-ar", "44100", "-ac", str(channels), "-c:a", "pcm_s16le", str(destination))


def render(name, library, theme, scratch):
    entries = library["sounds"]
    spec = {"theme": theme, "format": "wav", "mono": library.get("mono", False),
            "sounds": [{key: value for key, value in entry.items() if key not in APP_KEYS} for entry in entries]}
    folder = scratch / name
    spec_path = scratch / f"{name}.json"
    spec_path.write_text(json.dumps(spec))
    print(run("earshot", "make", "--spec", str(spec_path), "-o", str(folder)), end="", flush=True)
    manifest = {sound["name"]: sound for sound in json.loads((folder / "manifest.json").read_text())["sounds"]}
    failed = [sound_name for sound_name, sound in manifest.items() if not sound["ok"]]
    if failed:
        raise ValueError(f"earshot's audit failed for {', '.join(failed)}: change the seed or the design")

    channels = 1 if library.get("mono") else 2
    outputs = scratch / f"{name}-caf"
    outputs.mkdir()
    for entry in entries:
        count = entry.get("n", 1)
        for variant in range(1, count + 1):
            rendered = entry["name"] if count == 1 else f"{entry['name']}_{variant}"
            suffix = str(variant) if library.get("numbered") else ""
            convert(folder / manifest[rendered]["file"], outputs / f"{library['prefix']}{entry['name']}{suffix}.caf",
                    channels, entry.get("length"), entry.get("align", "start"))
    return outputs


def install(library, outputs):
    folder = RESOURCES / library["folder"]
    for old in folder.glob(f"{library['prefix']}*.caf"):
        old.unlink()
    for new in sorted(outputs.glob("*.caf")):
        shutil.move(new, folder / new.name)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--library", action="append", help="Only this library (repeatable). Default: all")
    args = parser.parse_args()
    for tool in ["earshot", "ffmpeg", "ffprobe"]:
        if not shutil.which(tool):
            parser.error(f"{tool} is required. docs/game-audio.md says how to install earshot")
    spec = json.loads(SPEC.read_text())
    libraries = spec["libraries"]
    names = args.library or list(libraries)
    unknown = set(names) - set(libraries)
    if unknown:
        parser.error(f"unknown library: {', '.join(sorted(unknown))}")

    if "game" in names:
        counts = {entry["name"]: entry.get("n", 1) for entry in libraries["game"]["sounds"]}
        INVENTORY.write_text(json.dumps(dict(sorted(counts.items())), indent=2) + "\n")
    # Render and normalize everything before touching Resources, so a failure leaves the app's sounds intact.
    with tempfile.TemporaryDirectory(prefix="app-sounds-") as scratch:
        rendered = {name: render(name, libraries[name], spec["theme"], Path(scratch)) for name in names}
        for name, outputs in rendered.items():
            if name in NORMALIZED:
                subprocess.run([sys.executable, str(NORMALIZER), "--write", "--library", name,
                                "--directory", str(outputs)], check=True)
        for name, outputs in rendered.items():
            install(libraries[name], outputs)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (ValueError, subprocess.CalledProcessError, OSError) as error:
        print(str(error), file=sys.stderr)
        if isinstance(error, subprocess.CalledProcessError):
            print(error.stderr, file=sys.stderr)
        sys.exit(1)
