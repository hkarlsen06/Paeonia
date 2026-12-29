"""Offline tests for release-record. Only Git and macOS signature calls are simulated."""

import contextlib
import hashlib
import importlib.machinery
import importlib.util
import io
import json
from pathlib import Path
import plistlib
import struct
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("release_record", str(Path(__file__).with_name("release-record")))
record = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
loader.exec_module(record)

HEAD = "a123456789" * 4
STAMP = HEAD[:9]
PRIVATE = "private name and signing identity"
BASE = {
    "PaeoniaConvexURL": "https://api.paeonia.no", "PaeoniaGitCommit": STAMP,
    "CFBundleShortVersionString": "1.0.0", "CFBundleVersion": "20261212.0745",
    "MinimumOSVersion": "27.1", "UIDeviceFamily": [1, 2], "DTPlatformName": "iphoneos",
    "DTSDKName": "iphoneos27.3", "DTSDKBuild": "24C123", "DTPlatformVersion": "27.3",
    "DTXcode": "2730", "DTXcodeBuild": "27C321", "CFBundleSupportedPlatforms": ["iPhoneOS"],
    "LocalOnly": PRIVATE,
}


def write(path, contents):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(contents)


def change(folder, **fields):
    path = folder / "Info.plist"
    path.write_bytes(plistlib.dumps({**plistlib.loads(path.read_bytes()), **fields}))


def binary(device=True):
    header = struct.pack("<8I", 0xFEEDFACF, 0x0100000C, 0, 2, 1, 24, 0, 0)
    return header + struct.pack("<6I", 0x32, 24, 2 if device else 7, 0x1B0100, 0x1B0300, 0)


class Console:
    def __init__(self):
        self.buffer = io.BytesIO()


class ReleaseRecordTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.repo = Path(tmp.name).resolve() / PRIVATE
        self.archive = self.repo / "build.xcarchive"
        self.app = self.archive / "Products/Applications/PaeoniaApp.app"
        self.plugin = self.app / "PlugIns/PaeoniaWidgetExtension.appex"
        self.share = self.app / "PlugIns/PaeoniaShare.appex"
        self.recipe = self.repo / "recipe"
        self.evidence = self.repo / "test-log"
        write(self.recipe, b"recorded steps")
        write(self.evidence, PRIVATE.encode())
        write(self.archive / "Info.plist", plistlib.dumps({"ApplicationProperties": {
            "ApplicationPath": "Applications/PaeoniaApp.app", "CFBundleIdentifier": record.APP,
            "CFBundleVersion": BASE["CFBundleVersion"], "CFBundleShortVersionString": "1.0.0",
            "SigningIdentity": PRIVATE,
        }}))
        self.sources = {
            "ios/Version.xcconfig": b"MARKETING_VERSION = 1.0.0\n",
            "ios/Paeonia.xcodeproj/project.pbxproj":
                b"IPHONEOS_DEPLOYMENT_TARGET = 27.1;\nDEVELOPMENT_TEAM = 48ZSLD4RMP;\n",
            **{name: ("locked " + name).encode() for name in record.LOCKS.values()},
        }
        for name, data in self.sources.items():
            write(self.repo / name, data)
        self.rights = {}
        for name, (identifier, point) in {"PaeoniaApp": (record.APP, None), **record.PLUGINS}.items():
            part = self.app / "PlugIns" / (name + ".appex") if point else self.app
            info = dict(BASE, CFBundleIdentifier=identifier, CFBundleExecutable=name,
                        CFBundlePackageType="XPC!" if point else "APPL")
            entitlements = {
                "application-identifier": record.TEAM + "." + identifier,
                "com.apple.developer.team-identifier": record.TEAM,
                "com.apple.security.application-groups": [record.GROUP], "get-task-allow": False,
            }
            if point:
                info.pop("PaeoniaGitCommit")
                info["NSExtension"] = {"NSExtensionPointIdentifier": point}
            else:
                entitlements.update({
                    "com.apple.developer.applesignin": ["Default"],
                    "com.apple.developer.associated-domains": ["applinks:paeonia.no"],
                    "com.apple.developer.siri": True,
                    "com.apple.developer.usernotifications.communication": True,
                    "com.apple.developer.usernotifications.time-sensitive": True,
                    "com.apple.developer.weatherkit": True,
                })
            if part in (self.app, self.plugin):
                entitlements["aps-environment"] = "production"
                entitlements["keychain-access-groups"] = [
                    record.TEAM + "." + identifier, record.TEAM + ".no.paeonia.shared",
                ]
            if part in (self.app, self.share):
                entitlements.setdefault("keychain-access-groups", []).append(record.TEAM + ".no.paeonia.app.share")
            self.rights[part] = entitlements
            write(part / "Info.plist", plistlib.dumps(info))
            write(part / name, binary())
            (part / name).chmod(0o755)
        self.args = [str(self.app), "--recipe", str(self.recipe), "--evidence", str(self.evidence)]
        self.status = b""
        self.commit_valid = True
        self.signature_valid = True
        self.authority = "Apple Distribution"
        self.calls = []
        self.tamper = False
        for mock in (patch.object(record, "ROOT", self.repo), patch.object(record, "command", self.command)):
            mock.start()
            self.addCleanup(mock.stop)

    def command(self, program, *args):
        self.calls.append((program, *args))
        if program == "/usr/bin/git":
            self.assertEqual(args[:2], ("-c", "core.fsmonitor=false"))
            args = args[2:]
            if args[0] == "status":
                return self.status, b""
            if args[0] == "ls-files":
                return b"H tracked\0", b""
            if args[0] == "cat-file":
                self.assertTrue(args[2].startswith(HEAD + ":"))
                return self.sources[args[2].split(":", 1)[1]], b""
            if args[0] == "rev-parse":
                return ((STAMP if "--short" in args else HEAD) + "\n").encode(), b""
            if args == ("verify-commit", HEAD):
                record.require(self.commit_valid, "commit rejected")
                return b"", PRIVATE.encode()
        self.assertEqual(program, "/usr/bin/codesign")
        folder = Path(args[-1])
        if args[0] == "--verify":
            record.require(self.signature_valid, "signature rejected")
            if self.tamper:
                write(self.app / "resource", b"altered while inspecting")
            return b"", b""
        if "--entitlements" in args:
            return plistlib.dumps(self.rights[folder]), b""
        return b"", f"Authority={self.authority}: {PRIVATE}\nTeamIdentifier={record.TEAM}\n".encode()

    def invoke(self, args=None, success=True):
        stdout, stderr = Console(), io.StringIO()
        with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
            result = record.main(self.args if args is None else args)
        output = stdout.buffer.getvalue()
        for secret in (PRIVATE, str(self.repo), record.TEAM, "https://", "test-log"):
            self.assertNotIn(secret, str(output) + stderr.getvalue())
        if not success:
            self.assertNotEqual(result, 0)
            self.assertEqual(output, b"")
        else:
            self.assertEqual(result, 0, stderr.getvalue())
            self.assertEqual(stderr.getvalue(), "")
        return output

    def test_archive_matches_app_and_checks_each_component(self):
        raw = self.invoke()
        self.assertEqual(raw, self.invoke([str(self.archive), *self.args[1:]]))
        result = json.loads(raw)
        self.assertEqual(result["kind"], "private_distribution_candidate")
        self.assertEqual(result["source"]["head"], HEAD)
        self.assertEqual(result["evidence_sha256"], [hashlib.sha256(PRIVATE.encode()).hexdigest()])
        self.assertEqual(len(result["components"]), 5)
        self.assertIn(("/usr/bin/git", "-c", "core.fsmonitor=false", "verify-commit", HEAD), self.calls)
        for folder in self.rights:
            self.assertIn(("/usr/bin/codesign", "--verify", "--deep", "--strict", str(folder)), self.calls)
            self.assertTrue(any("anchor apple generic" in str(c) and c[-1] == str(folder) for c in self.calls))

    def test_records_the_artifact_answer_without_assuming_an_exemption(self):
        self.assertIsNone(json.loads(self.invoke())["uses_non_exempt_encryption"])
        for answer in (True, False):
            change(self.app, ITSAppUsesNonExemptEncryption=answer)
            self.assertIs(json.loads(self.invoke())["uses_non_exempt_encryption"], answer)
        for invalid in (0, 1, "false"):
            change(self.app, ITSAppUsesNonExemptEncryption=invalid)
            self.invoke(success=False)

    def test_rejects_dirty_untracked_and_unsigned_source(self):
        for status in (b" M tracked\0", b"A  staged\0", b"?? untracked\0"):
            self.status = status
            self.invoke(success=False)
        self.status = b""
        self.commit_valid = False
        self.invoke(success=False)

    def test_stamp_must_be_the_exact_generated_revision_or_full_head(self):
        for invalid in (STAMP[:-1], STAMP + "-dirty", "b" * 40, "", "../../file"):
            change(self.app, PaeoniaGitCommit=invalid)
            self.invoke(success=False)
        change(self.app, PaeoniaGitCommit=HEAD)
        self.invoke()

    def test_rejects_changed_input_even_if_status_says_clean(self):
        write(self.repo / record.LOCKS["swiftpm"], b"changed")
        self.invoke(success=False)

    def test_requires_distinct_recipe_and_evidence(self):
        for args in ([str(self.app)], self.args[:3], [*self.args[:-1], str(self.recipe)]):
            self.invoke(args, success=False)

    def test_rejects_invalid_metadata_and_unexpected_components(self):
        for key, value in [
            ("CFBundleExecutable", "../../other"), ("CFBundleIdentifier", "another.app"),
            ("CFBundleShortVersionString", "0.1"), ("CFBundleVersion", "1"),
            ("MinimumOSVersion", "27.2"), ("UIDeviceFamily", [1]), ("DTSDKName", "iphoneos19.0"),
            ("DTXcode", PRIVATE), ("PaeoniaConvexURL", "https://example.test"),
        ]:
            with self.subTest(key=key):
                change(self.app, **{key: value})
                self.invoke(success=False)
                change(self.app, **{key: BASE.get(key, "PaeoniaApp" if key == "CFBundleExecutable" else record.APP)})
        change(self.plugin, CFBundleVersion="20261212.0800")
        self.invoke(success=False)
        change(self.plugin, CFBundleVersion=BASE["CFBundleVersion"])
        self.plugin.rename(self.plugin.with_name("Changed.appex"))
        self.invoke(success=False)

    def test_rejects_simulator_binary_even_if_device_metadata_matches(self):
        write(self.plugin / "PaeoniaWidgetExtension", binary(device=False))
        self.invoke(success=False)
        write(self.plugin / "PaeoniaWidgetExtension", binary()[:44])
        self.invoke(success=False)

    def test_draft_can_never_pass_as_a_distribution_record(self):
        self.status = b"?? change\0"
        for folder in self.rights:
            change(folder, CFBundleVersion="1", DTPlatformName="iphonesimulator", DTSDKName="iphonesimulator27.3",
                   CFBundleSupportedPlatforms=["iPhoneSimulator"])
            write(folder / folder.stem, binary(device=False))
        change(self.app, PaeoniaGitCommit=STAMP + "-dirty")
        result = json.loads(self.invoke(["--draft", str(self.app)]))
        self.assertEqual(result["kind"], "draft_only")
        self.assertEqual(result["source"]["stamp"], "unmatched")
        self.assertEqual(result["signing"], "not_checked")
        self.assertEqual(result["source"]["signature"], "not_checked")
        self.assertFalse(any(c[0].endswith("codesign") or "verify-commit" in c for c in self.calls))
        self.status = b""
        self.invoke(success=False)

    def test_rejects_development_unsigned_or_wrong_entitlements(self):
        self.signature_valid = False
        self.invoke(success=False)
        self.signature_valid = True
        self.authority = "Apple Development"
        self.invoke(success=False)
        self.authority = "Apple Distribution"
        for field, value in [
            ("get-task-allow", True), ("com.apple.developer.team-identifier", "OTHER"),
            ("application-identifier", "wrong"), ("aps-environment", "development"),
            ("keychain-access-groups", ["unrelated"]), ("com.apple.security.application-groups", []),
        ]:
            with patch.dict(self.rights[self.plugin], {field: value}):
                self.invoke(success=False)

    def test_the_share_menu_never_reaches_the_couples_keys(self):
        share = record.TEAM + ".no.paeonia.app.share"
        for groups in [[], [share, record.TEAM + ".no.paeonia.app"], [record.TEAM + ".no.paeonia.shared"]]:
            with patch.dict(self.rights[self.share], {"keychain-access-groups": groups}):
                self.invoke(success=False)

    def test_rejects_tampering_during_or_after_checks(self):
        saved = self.repo / "saved"
        write(saved, self.invoke())
        comparing = [*self.args, "--check", str(saved)]
        self.invoke(comparing)
        write(self.evidence, b"changed evidence")
        self.invoke(comparing, success=False)
        write(self.evidence, PRIVATE.encode())
        write(self.plugin / "extra", b"changed nested resource")
        self.invoke(comparing, success=False)
        self.tamper = True
        self.invoke(success=False)

    def test_paths_cannot_escape_selected_artifact(self):
        change(self.archive, ApplicationProperties={"ApplicationPath": "../elsewhere"})
        self.invoke([str(self.archive), *self.args[1:]], success=False)
        self.invoke([str(self.app / ".." / self.app.name), *self.args[1:]], success=False)
        link = self.repo / "symlink"
        link.symlink_to(self.evidence)
        self.invoke([*self.args[:-1], str(link)], success=False)
        (self.plugin / "file").symlink_to(self.evidence)
        self.invoke(success=False)

    def test_unexpected_linked_or_special_files_are_never_read(self):
        import os
        item = self.app / "resource"
        os.link(self.evidence, item)
        self.invoke(success=False)
        item.unlink()
        os.mkfifo(item)
        self.invoke(success=False)

    def test_private_inputs_and_effects_do_not_leak_on_errors(self):
        self.invoke([str(self.app), "--unknown", PRIVATE], success=False)
        self.invoke([*self.args, "--check", str(self.repo / "missing")], success=False)
        write(self.app / "Info.plist", PRIVATE.encode())
        self.invoke(success=False)


if __name__ == "__main__":
    unittest.main()
