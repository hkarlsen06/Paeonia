"""Prove that neither an incomplete local log nor a readable canary passes the rehearsal."""
import base64
import contextlib
import io
import json
from pathlib import Path
import runpy
import unittest

proof = runpy.run_path(str(Path(__file__).with_name("run")))
check_events = proof["check_events"]
invite = base64.urlsafe_b64encode(bytes(range(88))).rstrip(b"=")
marker = "proof-synthetic-event"
picture = b"synthetic-image" * 20
identifiers = [
    "pairing:create_pairing_invite", "pairing:preview_pairing_invite", "pairing:accept_pairing_invite",
    "encryption:propose_epoch", "encryption:accept_epoch", "encryption:directory_state",
    "stories:set_note", "stories:post_story", "stories:get_stories",
    "threads:create_couple_thread_with_message", "threads:send_thread_message", "threads:edit_thread_message",
    "threads:get_conversation_threads", "threads:get_thread_messages",
]


def events(**last):
    rows = [dict(kind="Completion", timestamp=2, success=None, error=None, returnBytes=24, identifier=operation)
            for operation in identifiers]
    rows[-1].update(last)
    return [json.dumps(row).encode() for row in rows]


class Controls(unittest.TestCase):
    def test_requires_each_successful_operation_in_this_window(self):
        complete = events()
        with contextlib.redirect_stdout(io.StringIO()):
            check_events(b"\n".join(complete), 1, marker, picture, invite)
        for index, operation in enumerate(identifiers):
            with self.subTest(operation=operation), self.assertRaises(SystemExit):
                check_events(b"\n".join(complete[:index] + complete[index + 1:]), 1, marker, picture, invite)

    def test_missing_and_failed_events_never_count(self):
        for mutation in [dict(kind="Progress"), dict(timestamp=0), dict(success=False), dict(error="refused"),
                         dict(returnBytes=None), dict(returnBytes=0)]:
            with self.subTest(mutation=mutation), self.assertRaises(SystemExit):
                check_events(b"\n".join(events(**mutation)), 1, marker, picture, invite)
        for raw in (b"", b"\n".join(events()) + b"\npartial"):
            with self.assertRaises(SystemExit):
                check_events(raw, 1, marker, picture, invite)

    def test_raw_or_encoded_private_invitation_fails_even_among_complete_events(self):
        for value in proof["invite_needles"](invite):
            with self.assertRaisesRegex(SystemExit, "Plaintext canary"):
                check_events(b"\n".join(events() + [value]), 1, marker, picture, invite)

    def test_marker_or_picture_fails_even_if_all_events_exist(self):
        for secret in [marker.encode(), picture, base64.b64encode(picture)]:
            record = json.dumps({"timestamp": 3, "result": secret.decode("ascii")}).encode()
            with self.assertRaises(SystemExit):
                check_events(b"\n".join(events() + [record]), 1, marker, picture, invite)


class IsolatedDeploymentControls(unittest.TestCase):
    def test_retries_only_an_identical_local_setting_once(self):
        from isolated import Disposable
        from types import SimpleNamespace
        from unittest.mock import patch
        client = object.__new__(Disposable)
        client.binary, client.env, client.backend = "local-cli", {}, "local-only"
        arguments = ["env", "set", "LOCAL_VALUE"]
        fail = SimpleNamespace(returncode=1, stderr="concurrent synthetic-value")
        ok = SimpleNamespace(returncode=0, stdout="done")
        with patch("isolated.subprocess.run", side_effect=[fail, ok]) as run, \
             patch.object(client, "local", return_value=True) as local, \
             patch("isolated.time.sleep"), contextlib.redirect_stderr(io.StringIO()) as output:
            self.assertEqual(client.cli(*arguments, value="synthetic-value"), "done")
            self.assertEqual(local.call_count, 2)
            self.assertEqual(run.call_count, 2)
            self.assertEqual(run.call_args_list[0], run.call_args_list[1])
            self.assertNotIn("synthetic-value", output.getvalue())

        for command, checks, attempts in ((arguments, [True, False], 1),
                                          (arguments, [True, True], 2),
                                          (["import", "fixture"], [True], 1)):
            with self.subTest(command=command, checks=checks), \
                 patch("isolated.subprocess.run", return_value=fail) as run, \
                 patch.object(client, "local", side_effect=checks), \
                 patch("isolated.time.sleep"), contextlib.redirect_stderr(io.StringIO()) as output:
                with self.assertRaises(SystemExit) as refused:
                    client.cli(*command, value="synthetic-value")
                self.assertEqual(run.call_count, attempts)
                self.assertNotIn("synthetic-value", output.getvalue() + str(refused.exception))


if __name__ == "__main__":
    unittest.main()
