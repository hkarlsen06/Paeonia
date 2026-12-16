"""Emit the licence notices for the Apple target graph from the locked sources."""
import json
from pathlib import Path
import sys

metadata = json.load(sys.stdin)
entries = []
for crate in sorted(metadata["packages"], key=lambda p: p["name"]):
    if crate["name"] in ("paeonia-cpace", "rustc_version", "semver"):
        continue  # Our own bridge and two host-only build dependencies.
    folder = Path(crate["manifest_path"]).parent
    if crate["name"] == "pake-cpace":
        title = "CPace · 1Password · 7e2e42c7d359969f4356292c2bd2cf3ff6eeeecc"
        file = folder / "LICENSE-MIT.txt"
    else:
        title = crate["name"] + " " + crate["version"]
        file = folder / ("LICENSE-MIT" if "MIT" in crate["license"] else "LICENSE")
    notice = "\n".join(line.rstrip() for line in file.read_text().strip().splitlines())
    entries.append(f"{title}\n{crate['repository']}\n\n{notice}")
print("\n\n".join(entries))
