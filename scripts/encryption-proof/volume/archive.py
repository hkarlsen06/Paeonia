"""Build a local v3 transfer and independently read every ZIP member, including its CRC."""
import hashlib
import json
import sys
import zlib
from pathlib import Path
from zipfile import ZipFile

mode, scratch, case, workspace = sys.argv[1:]
work = Path(scratch)
inputs = json.loads((work / "fixture.json").read_bytes())
rows = inputs["rows"]
damaged = case == "damaged"
if sys.flags.optimize or len(rows) != 500 or case not in ("clean", "damaged"):
    raise SystemExit("Expected 500 fixtures and enabled assertions")

identity = {key: inputs[key] for key in ("user_id", "export_id", "scope_hash")}
messages = [row["message"] for row in rows]
assets = [row["asset"] for row in rows]
attachments = [{"message_id": m["id"], "media_asset_id": a["id"]} for m, a in zip(messages, assets)]
if damaged:
    assets[-1].update(rows[-1]["damaged"])

# Put media metadata in a different part from the manifest and the file bodies.
groups = [assets[start:start + 50] for start in range(0, len(assets), 50)]
count = 2 + len(groups)
names = [f"Paeonia-my-data-2026-12-14-part-{n}-of-{count}.zip" for n in range(1, count + 1)]
tables = {
    "chat/thread_messages.json": (0, messages),
    "chat/thread_message_media.json": (0, attachments),
    "files/media_assets.json": (1, assets),
}
manifest = {
    "format": "paeonia-data-export", "format_version": 3, "user_id": inputs["user_id"],
    "export_id": inputs["export_id"], "includes_files": True, "zip_files": names,
    "media_files": {"included": len(rows), "left_out": 0},
    "files": [{"path": path, "table": Path(path).stem, "zip_file": names[index], "entries": len(items)}
              for path, (index, items) in tables.items()],
}


def payload(value):
    return json.dumps(value, separators=(",", ":")).encode()


def write_part(number, entries):
    header = []
    for kind, path, content, size in entries:
        length = content.stat().st_size if isinstance(content, Path) else len(content)
        header.append(dict(kind=kind, path=path, bytes=length, size=size or length))
    encoded = payload(dict(identity, version=3, part_number=number, part_count=count, entries=header))
    part = work / f"part-{number}"
    digest = hashlib.sha256()
    with part.open("xb") as stream:
        prefix = len(encoded).to_bytes(4, "big") + encoded
        stream.write(prefix)
        digest.update(prefix)
        for _, _, content, _ in entries:
            chunk = content.read_bytes() if isinstance(content, Path) else content
            stream.write(chunk)
            digest.update(chunk)
    size = part.stat().st_size
    assert size <= 96 * 1024 * 1024
    return dict(identity, part_number=number, file_name=names[number - 1], byte_size=size,
                url=part.as_uri(), expires_at=64092211200, sha256=digest.hexdigest())


def prepare():
    parts = [[("index", "README.md", b"Synthetic", None),
              ("index", "manifest.json", payload(manifest), None)], []]
    for path, (index, items) in tables.items():
        raw = payload(items)
        compressor = zlib.compressobj(wbits=-15)
        compressed = compressor.compress(raw) + compressor.flush()
        parts[index].append(("rows", path, compressed, len(raw)))
    for group in groups:
        parts.append([("media", a["file"], work / ("damaged" if damaged and a is assets[-1] else a["id"]), None)
                      for a in group])
    links = [write_part(n, entries) for n, entries in enumerate(parts, 1)]
    (work / "links.json").write_bytes(payload(links))


def verify():
    directory = Path(workspace)
    assert sorted(p.name for p in directory.iterdir()) == sorted(names)
    expected = {a["file"][:-4] + ".jpg": r["digest"] for a, r in zip(assets, rows)}
    assert len(set(expected.values())) == len(rows)
    if damaged:
        del expected[assets[-1]["file"][:-4] + ".jpg"]
    documents = {}
    for name in names:
        with ZipFile(directory / name) as archive:
            for entry in archive.infolist():
                data = archive.read(entry)
                path = entry.filename
                if path.endswith(".jpg"):
                    assert hashlib.sha256(data).hexdigest() == expected.pop(path), "wrong JPEG bytes"
                elif path == "README.md":
                    assert name == names[0] and data == b"Synthetic" and path not in documents
                    documents[path] = True
                else:
                    assert path not in documents and b"p1." not in data and b"encrypted_descriptor" not in data
                    assert name == names[tables[path][0] if path in tables else 0]
                    documents[path] = json.loads(data)
    assert not expected, "missing images"
    assert documents.pop("README.md")
    manifest["media_files"] = {"included": len(rows) - damaged, "left_out": int(damaged)}
    assert documents.pop("manifest.json") == manifest
    if damaged:
        assert documents.pop("unavailable.json") == {"verification_failed": {"files/media_assets.json": {"file": 1}}}
    assert documents.pop("chat/thread_message_media.json") == attachments
    bodies = documents.pop("chat/thread_messages.json")
    files = documents.pop("files/media_assets.json")
    assert len(bodies) == len(files) == len(rows) and not documents
    for n, (body, asset, original) in enumerate(zip(bodies, files, assets), 1):
        assert body["body"] == f"Bilde {n} 🌸" and body["id"] == original["reserved_parent_id"]
        assert body["sender_user_id"] == inputs["user_id"] == asset["owner_user_id"]
        assert asset["id"] == original["id"] and asset["accessibility_text"] == f"Mønster {n}"
        assert asset["width"] == inputs["width"] and asset["height"] == inputs["height"]
        assert asset["mime_type"] == "image/jpeg" and "reserved_by_client_operation_id" not in asset
        if damaged and n == len(rows):
            assert asset["file"] is None and asset["unavailable_fields"] == {"verification_failed": ["file"]}
        else:
            assert asset["file"] == original["file"][:-4] + ".jpg" and "unavailable_fields" not in asset
    size = sum((directory / name).stat().st_size for name in names)
    print(f"{case}: {len(files) - damaged} exact JPEGs, {len(bodies)} messages and descriptions, "
          f"{int(damaged)} omissions, {size} ZIP bytes")


{"prepare": prepare, "verify": verify}[mode]()
