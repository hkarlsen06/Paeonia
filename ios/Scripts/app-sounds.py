#!/usr/bin/env python3
"""Make every bundled app sound with earshot from ios/Scripts/app-sounds.json. See docs/features/sounds.md.

Each library in the spec becomes one `earshot make --spec` call, so its sounds share one theme and
one level. A sound with several layers (`voices`, or a list of designs in `sound`) is rendered once
per layer and the layers are mixed. The mix is converted to the app's CAF format, its tail faded at
`tail` seconds and its file padded or cut to `length` where the app needs an exact one. Game and
call sounds go through normalize-game-sounds.py, which owns their loudness, before anything replaces
the files in Resources. An entry marked `recorded` keeps the recording already in Resources. An entry
with `pitches` gets one variant per note, in order, for a sound that climbs a scale.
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
# Libraries the normalizer checks.
NORMALIZED = {"game", "call"}
# Keys this script reads. The rest of an entry goes to earshot as it is.
APP_KEYS = {"length", "align", "tail", "voices", "recorded"}
CUT_FADE = 0.04
LONGEST_TAIL_FADE = 0.6


def run(*args):
    return subprocess.run(args, check=True, capture_output=True, text=True).stdout


def duration(path):
    return float(run("ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", str(path)))


def layers(entry):
    """The earshot entries one app sound mixes, one per voice or per design."""
    base = {key: value for key, value in entry.items() if key not in APP_KEYS}
    if "voices" in entry:
        return [{**base, "voice": voice} for voice in entry["voices"]]
    if isinstance(entry.get("sound"), list):
        # A layer is a design id, or an object with its own fields, such as the pitch of a pop.
        return [{**base, **(sound if isinstance(sound, dict) else {"sound": sound})} for sound in entry["sound"]]
    return [base]


def takes(entry):
    """The entries earshot renders for one app sound: the entry itself, or one per note of `pitches`.
    A layer with a pitch of its own keeps it, so only the layers without one climb."""
    if "pitches" not in entry:
        return [entry]
    base = {key: value for key, value in entry.items() if key != "pitches"}
    return [{**base, "name": take_name(entry, variant), "pitch": pitch}
            for variant, pitch in enumerate(entry["pitches"], start=1)]


def take_name(entry, variant):
    return f"{entry['name']}_note{variant}" if "pitches" in entry else entry["name"]


def variant_count(entry):
    return len(entry["pitches"]) if "pitches" in entry else entry.get("n", 1)


def file_names(library, entry):
    count = variant_count(entry)
    return [f"{library['prefix']}{entry['name']}{variant if library.get('numbered') else ''}.caf"
            for variant in range(1, count + 1)]


def convert(sources, destination, channels, tail=None, length=None, align="start"):
    """Mixes the layers into a 44.1 kHz 16-bit PCM CAF. `tail` fades the ring-out so the sound ends
    there. `length` pads with silence or cuts to an exact length, and `align` "end" pads before
    the sound, for a cue whose last moment must land on a beat."""
    inputs = [arg for source in sources for arg in ("-i", str(source))]
    if len(sources) > 1:
        mix = "".join(f"[{index}:a]" for index in range(len(sources)))
        filters = [f"{mix}amix=inputs={len(sources)}:duration=longest:normalize=0,volume=-3dB"]
    else:
        filters = ["[0:a]anull"]
    actual = max(duration(source) for source in sources)
    if tail and actual > tail:
        fade = min(LONGEST_TAIL_FADE, tail * 0.4)
        filters.append(f"afade=t=out:st={tail - fade}:d={fade},atrim=end={tail}")
        actual = tail
    if length:
        if align == "end" and actual > length:
            raise ValueError(f"{destination.name}: {actual:.2f} s is longer than its length; shorten its dur")
        if align == "end":
            filters.append(f"adelay={round((length - actual) * 1000)}:all=1")
        elif actual > length:
            filters.append(f"afade=t=out:st={length - CUT_FADE}:d={CUT_FADE}")
        filters.append(f"apad=whole_dur={length},atrim=end={length}")
    run("ffmpeg", "-v", "error", "-y", *inputs, "-filter_complex", ",".join(filters),
        "-ar", "44100", "-ac", str(channels), "-c:a", "pcm_s16le", str(destination))


def render(name, library, theme, scratch):
    """Renders the library's earshot entries into scratch and returns the folder of finished CAFs."""
    entries = [entry for entry in library["sounds"] if not entry.get("recorded")]
    outputs = scratch / f"{name}-caf"
    outputs.mkdir()
    if not entries:
        return outputs
    sounds = []
    for take in (take for entry in entries for take in takes(entry)):
        parts = layers(take)
        for index, part in enumerate(parts):
            sounds.append({**part, "name": take["name"] if len(parts) == 1 else f"{take['name']}__{index}"})
    spec = {"theme": theme, "format": "wav", "mono": library.get("mono", False), "sounds": sounds}
    folder = scratch / name
    spec_path = scratch / f"{name}.json"
    spec_path.write_text(json.dumps(spec))
    print(run("earshot", "make", "--spec", str(spec_path), "-o", str(folder)), end="", flush=True)
    manifest = {sound["name"]: sound for sound in json.loads((folder / "manifest.json").read_text())["sounds"]}
    failed = [sound_name for sound_name, sound in manifest.items() if not sound["ok"]]
    if failed:
        raise ValueError(f"earshot's audit failed for {', '.join(failed)}: change the seed or the design")

    channels = 1 if library.get("mono") else 2
    for entry in entries:
        count = len(layers(entry))
        for variant, file_name in enumerate(file_names(library, entry), start=1):
            take = take_name(entry, variant)
            stems = [take] if count == 1 else [f"{take}__{index}" for index in range(count)]
            rendered = [stem if entry.get("n", 1) == 1 else f"{stem}_{variant}" for stem in stems]
            convert([folder / manifest[stem]["file"] for stem in rendered], outputs / file_name, channels,
                    entry.get("tail"), entry.get("length"), entry.get("align", "start"))
    return outputs


def install(library, outputs):
    folder = RESOURCES / library["folder"]
    recorded = {file_name for entry in library["sounds"] if entry.get("recorded")
                for file_name in file_names(library, entry)}
    missing = sorted(file_name for file_name in recorded if not (folder / file_name).exists())
    if missing:
        raise ValueError(f"recorded sounds missing from {folder}: {', '.join(missing)}")
    for old in folder.glob(f"{library['prefix']}*.caf"):
        if old.name not in recorded:
            old.unlink()
    for new in sorted(outputs.glob("*.caf")):
        shutil.move(new, folder / new.name)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--library", action="append", help="Only this library (repeatable). Default: all")
    args = parser.parse_args()
    for tool in ["earshot", "ffmpeg", "ffprobe"]:
        if not shutil.which(tool):
            parser.error(f"{tool} is required. docs/features/sounds.md says how to install earshot")
    spec = json.loads(SPEC.read_text())
    libraries = spec["libraries"]
    names = args.library or list(libraries)
    unknown = set(names) - set(libraries)
    if unknown:
        parser.error(f"unknown library: {', '.join(sorted(unknown))}")

    if "game" in names:
        counts = {entry["name"]: variant_count(entry) for entry in libraries["game"]["sounds"]}
        INVENTORY.write_text(json.dumps(dict(sorted(counts.items())), indent=2) + "\n")
    # Render and normalize everything before touching Resources, so a failure leaves the app's sounds intact.
    with tempfile.TemporaryDirectory(prefix="app-sounds-") as scratch:
        rendered = {name: render(name, libraries[name], spec["theme"], Path(scratch)) for name in names}
        for name, outputs in rendered.items():
            files = sorted(path.name for path in outputs.glob("*.caf"))
            # A library with only recorded sounds renders nothing.
            if name in NORMALIZED and files:
                subprocess.run([sys.executable, str(NORMALIZER), "--write", "--library", name,
                                "--directory", str(outputs), "--only", *files], check=True)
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
