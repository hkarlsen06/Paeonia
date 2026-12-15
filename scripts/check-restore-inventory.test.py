#!/usr/bin/env python3
"""Exercise the offline restore check through its CLI with synthetic exports."""

import json
from pathlib import Path
import stat
import subprocess
import tempfile
import unittest
import warnings
import zipfile


COMMAND = Path(__file__).with_name("check-restore-inventory")
PRIVATE = "example-only-do-not-log"
WORKER = "_components/analyticsWorkpool/_components/batchWorker/"


def lines(*rows):
    return "".join(json.dumps(row) + "\n" for row in rows)


def snapshot():
    return {
        "README.md": "Portable export",
        "_tables/documents.jsonl": lines(
            {"name": "users", "id": 1}, {"name": "encryption_devices", "id": 2}, {"name": "thread_messages", "id": 3}
        ),
        "users/generated_schema.jsonl": '"never"\n',
        "users/documents.jsonl": lines({"_id": "a", "private": PRIVATE}, {"_id": "b", "links": ["a", "c"]}),
        "encryption_devices/documents.jsonl": lines({"_id": "old", "revoked_at": "2026-12-13"}),
        "thread_messages/documents.jsonl": "",
        "_storage/documents.jsonl": lines({"_id": "file", "sha256": "example", "size": len(PRIVATE)}),
        "_storage/file.bin": PRIVATE,
        WORKER + "_tables/documents.jsonl": lines({"name": "workerState", "id": 3}),
        WORKER + "workerState/documents.jsonl": lines({"_id": "job", "cancelled": True}),
        WORKER + "_storage/documents.jsonl": "",
    }


class RestoreInventory(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.source = self.root / (PRIVATE + ".zip")
        self.reference = self.root / "trusted.json"
        self.write(snapshot())

    def write(self, entries):
        with zipfile.ZipFile(self.source, "w") as archive:
            for path, value in entries.items():
                archive.writestr(path, value)

    def command(self, action, expected):
        result = subprocess.run([COMMAND, action, self.source, self.reference], capture_output=True, text=True)
        diagnostic = result.stdout + result.stderr
        self.assertNotIn(PRIVATE, diagnostic)
        self.assertNotIn("Traceback", diagnostic)
        self.assertEqual(result.returncode, expected, diagnostic)

    def test_repacked_exports_and_reordered_objects_match(self):
        self.command("record", 0)
        before = self.reference.read_bytes()
        self.assertEqual(stat.S_IMODE(self.reference.stat().st_mode), 0o600)
        self.assertNotIn(PRIVATE.encode(), before)
        self.assertNotIn(b"encryption_devices", before)
        export = snapshot()
        export["users/documents.jsonl"] = (
            '{"links":["a","c"],"_id":"b"}\r\n{"private":"' + PRIVATE + '","_id":"a"}'
        )
        self.write(dict(reversed(export.items())))
        self.command("check", 0)
        self.assertEqual(self.reference.read_bytes(), before)

    def test_a_removed_record_restored_or_a_revocation_undone_blocks_recovery(self):
        self.command("record", 0)
        for member, restored in [
            ("encryption_devices/documents.jsonl", lines({"_id": "old"})),
            ("thread_messages/documents.jsonl", lines({"_id": "deleted", "body": PRIVATE})),
            ("users/documents.jsonl", lines({"_id": "a", "private": PRIVATE})),
            ("users/documents.jsonl", lines({"_id": "a", "private": PRIVATE}, {"_id": "b", "links": ["c", "a"]})),
            ("_storage/documents.jsonl", ""),
            ("_storage/file.bin", "replacement"),
            (WORKER + "workerState/documents.jsonl", lines({"_id": "job", "cancelled": False})),
            (WORKER + "_storage/documents.jsonl", lines({"_id": "removed-file"})),
            ("future_table/documents.jsonl", lines({"_id": "extra"})),
        ]:
            with self.subTest(member=member):
                self.write({**snapshot(), member: restored})
                self.command("check", 1)

    def test_an_empty_table_is_distinct_from_an_absent_table(self):
        self.command("record", 0)
        data = snapshot()
        del data["thread_messages/documents.jsonl"]
        self.write(data)
        self.command("check", 1)

    def test_hourly_and_inventory_only_exports_are_supported(self):
        data = snapshot()
        del data["_storage/file.bin"]
        self.write(data)
        self.command("record", 0)
        self.command("check", 0)
        del data["_storage/documents.jsonl"]
        self.write(data)
        self.command("check", 1)
        self.reference.unlink()
        self.command("record", 0)
        self.command("check", 0)

    def test_malformed_rows_never_become_a_reference(self):
        for body in [
            "[]", "null", "{}", '{"_id":"x","_id":"y"}',
            '{"_id":"x","v":NaN}', '{"_id":"x","v":1e5000}',
            lines({"_id": "a"}, {"_id": "a"}), PRIVATE, b"\xff",
        ]:
            with self.subTest(body=body):
                self.write({**snapshot(), "users/documents.jsonl": body})
                self.command("record", 2)
                self.assertFalse(self.reference.exists())

    def test_ambiguous_path_or_empty_snapshot_is_refused(self):
        self.write({"README.md": "incomplete"})
        self.command("record", 2)
        for path in ("../users/documents.jsonl", "/users/documents.jsonl", "users//documents.jsonl",
                     "users\\documents.jsonl", "users/documents.jsonl.1", "_storage/../" + PRIVATE,
                     "_components/other/_storage/unknown.bin"):
            with self.subTest(path=path):
                self.write({**snapshot(), path: PRIVATE})
                self.command("record", 2)
        self.write(snapshot())
        with warnings.catch_warnings(), zipfile.ZipFile(self.source, "a") as archive:
            warnings.simplefilter("ignore", UserWarning)
            archive.writestr("users/documents.jsonl", "")
        self.command("record", 2)

    def test_links_cannot_substitute_an_input_or_reference(self):
        self.command("record", 0)
        protected = self.root / "protected.json"
        self.reference.rename(protected)
        self.reference.symlink_to(protected)
        self.command("check", 2)
        self.reference.unlink()
        protected.rename(self.reference)
        with zipfile.ZipFile(self.source, "a") as archive:
            link = zipfile.ZipInfo("_storage/other.bin")
            link.external_attr = (stat.S_IFLNK | 0o777) << 16
            archive.writestr(link, PRIVATE)
        self.command("check", 2)

    def test_invalid_reference_or_corrupt_zip_cannot_match_or_replace_existing_reference(self):
        self.command("check", 2)
        self.command("record", 0)
        reference = self.reference.read_bytes()
        self.write({**snapshot(), "_storage/file.bin": "changed"})
        self.command("record", 2)
        self.assertEqual(self.reference.read_bytes(), reference)
        self.reference.write_text('{"sha256":"' + PRIVATE + '"}')
        self.command("check", 2)
        self.reference.write_bytes(reference)
        self.source.write_bytes(self.source.read_bytes().replace(b"Portable export", b"Xortable export"))
        self.command("check", 2)


if __name__ == "__main__":
    unittest.main()
