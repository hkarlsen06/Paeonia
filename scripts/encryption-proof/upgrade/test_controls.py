"""Offline controls for the local upgrade proof. No account or server is needed."""
import hashlib
import io
import json
from types import SimpleNamespace
import unittest
from unittest.mock import patch
import urllib.error

from fixtures import ALICE, BOB, MEMBERS
from journey import check_retirement, directory, native_configuration
from sandbox import ExistingFixtures, Failure, Sandbox, helpers, local_file_url
from snapshots import imported_rows


class UpgradeControls(unittest.TestCase):
    def test_cutoff_uses_the_next_utc_plus_fourteen_day_and_the_page_finishes_once(self):
        # Noon UTC on Jan 1 is already Jan 2 in UTC+14.
        row = {"_creationTime": 1704110400000, "_id": "first", "retired_on": "2024-01-03"}
        def verify(*records):
            it = iter(records)
            db = SimpleNamespace(operator=lambda *_: None, cli=lambda *_: json.dumps(next(it)),
                                 wait_for=lambda done, _: self.assertTrue(done()))
            check_retirement(db)
        verify([row], [row], [row])
        for bad in ([], [row, row], [dict(row, _id="second")], [dict(row, pending_refresh={})]):
            with self.assertRaises(Failure):
                verify([row], [row], bad)
        with self.assertRaises(Failure):
            verify([row], [dict(row, retired_on="2024-01-02")])
        with self.assertRaises(AssertionError):
            verify([dict(row, pending_refresh={})])

    def test_simulator_only_receives_verified_fixture_owners_on_the_same_instance(self):
        calls = []
        def query(who, path):
            self.assertEqual(path, "encryption:directory_state")
            def account(member):
                return dict(user_id=member, accounts=[{}], devices=[{}])
            return dict(couple_id="pair", account=dict(account(who), import_phase="offered"),
                        partner=account(BOB if who == ALICE else ALICE),
                        epochs=[dict(couple_id="pair", accepted_by=BOB)])
        def fixture(root, owner, install):
            calls.append((root, owner, install))
            return {"local": {install: owner}}
        db = SimpleNamespace(query=query, local=lambda: True, root="fixture", url="http://127.0.0.1:3490",
                             people={who: {"id": who} for who in MEMBERS})
        pair = SimpleNamespace(db=db, ids={who: who for who in MEMBERS}, couple="pair")
        clerk = SimpleNamespace(tickets=lambda: ["one", "two"])
        result = json.loads(native_configuration(pair, clerk, fixture, {"frame": "fixture"}))
        self.assertEqual(calls, [("fixture", ALICE, "first"), ("fixture", BOB, "second")])
        self.assertEqual(result["first"], dict(id=ALICE, token="one", local={"first": ALICE}))
        self.assertEqual(result["second"], dict(id=BOB, token="two", local={"second": BOB}))
        calls.clear()
        for changed in [dict(local=lambda: False), dict(query=lambda who, path: query(BOB, path))]:
            with patch.dict(vars(db), changed), self.assertRaises(Failure):
                native_configuration(pair, clerk, fixture, {})
            self.assertFalse(calls)

    def test_storage_origin_stays_on_the_expected_loopback_port(self):
        target = "http://127.0.0.1:3491/media?asset=synthetic"
        self.assertEqual(local_file_url(target.replace("127.0.0.1", "localhost"), 3491), target)
        for origin in ["https://example.invalid", "http://127.0.0.1:3490", "http://user@localhost:3491",
                       "http://127.0.0.1.example.invalid:3491", "file:///tmp", "https://localhost:3491"]:
            with self.subTest(origin=origin), self.assertRaises(Failure):
                local_file_url(origin + "/media", 3491)

    def test_fixture_lookup_cannot_create_or_modify_users(self):
        client = ExistingFixtures("sk_test_offline", "https://offline.invalid")
        with patch.object(helpers["Clerk"], "api", return_value=[]):
            with self.assertRaises(Failure):
                client.tickets()
            for path in ["/users", "/email_addresses", "/sign_in_tokens"]:
                with self.subTest(path=path), self.assertRaises(Failure):
                    client.api("POST", path, {"user_id": "other"})

    def test_wrong_account_or_missing_test_flag_cannot_receive_a_ticket(self):
        user = dict(id="fixture", external_id="paeonia-test-first", email_addresses=[{"id": "synthetic"}],
                    public_metadata={"paeonia_test_account": True}, external_accounts=[])
        for change in [dict(public_metadata={}), dict(external_id="other"), dict(external_accounts=["linked"]),
                       dict(email_addresses=[])]:
            with self.subTest(field=next(iter(change))), patch.object(
                helpers["Clerk"], "api", return_value=[{**user, **change}]
            ), self.assertRaises((Failure, SystemExit)):
                ExistingFixtures("sk_test_offline", "https://offline.invalid").tickets()

    def test_refusal_requires_an_access_error(self):
        def reject(code):
            body = json.dumps({"status": "error", "errorData": {"code": code, "message": "synthetic 42501"}})
            raise urllib.error.HTTPError("http://127.0.0.1", 560, "", None, io.BytesIO(body.encode()))

        db = SimpleNamespace(local=lambda: True, people={ALICE: {"token": "offline"}})
        for code in ("42501", "23505", "55000", None):
            db.call = lambda *args: reject(code) if code else {}
            with self.subTest(code=code):
                if code == "42501":
                    Sandbox.rpc(db, ALICE, "mutation", "stories:set_note", {}, deny=True)
                else:
                    with self.assertRaises(Failure):
                        Sandbox.rpc(db, ALICE, "mutation", "stories:set_note", {}, deny=True)

    def test_first_vault_requires_one_owner_and_a_private_import_offer(self):
        own = dict(user_id=ALICE, accounts=[{}], devices=[{}], import_phase="offered")
        peer = dict(user_id=ALICE, accounts=[{}], devices=[{}])
        other = dict(user_id=BOB, accounts=[], devices=[])
        states = {
            ALICE: dict(account=own, partner=other, couple_id="pair", epochs=[]),
            BOB: dict(account=other, partner=peer, couple_id="pair", epochs=[]),
        }
        db = SimpleNamespace(query=lambda who, _: states[who])
        pair = SimpleNamespace(db=db, ids={who: who for who in MEMBERS}, couple="pair")
        directory(pair, (ALICE,))
        for target, change in [(peer, dict(import_phase="offered")), (other, dict(accounts=[{}], devices=[{}])),
                               (own, dict(import_phase="complete")), (states[BOB], dict(epochs=[{}]))]:
            with self.subTest(field=next(iter(change))), patch.dict(target, change), self.assertRaises(Failure):
                directory(pair, (ALICE,))

    def test_imported_fields_match_their_owners_and_replace_the_source(self):
        pair = SimpleNamespace(ids={ALICE: ALICE}, picture=SimpleNamespace(data=b"old photo"))
        picture = b"new file"
        media = dict(encrypted_descriptor="p1.is.alice.file", accessibility_text="p1.ig.alice.description",
                     mime_type="application/octet-stream", byte_size=len(picture), sha256=hashlib.sha256(picture).hexdigest())
        story = dict(caption="p1.is.alice.caption")
        profile = dict(user_id=ALICE, name_revision="name", sealed_display_name="p1.ip.alice.profile")
        note = dict(user_id=BOB, text="p1.is.bob.note")
        message = dict(sender_user_id=ALICE, sealed_body="p1.is.alice.chat", body_revision="body")
        tables = dict(profiles=[profile], couple_notes=[note], thread_messages=[message])
        imported_rows(pair, tables, story, media, picture)
        for target, change in [(media, dict(sha256="mismatch")), (media, dict(accessibility_text="old")),
                               (message, dict(body="old")), (profile, dict(display_name="old")),
                               (note, dict(text="p1.is.alice.note")), (story, dict(caption="old"))]:
            with self.subTest(field=next(iter(change))), patch.dict(target, change), self.assertRaises(Failure):
                imported_rows(pair, tables, story, media, picture)


if __name__ == "__main__":
    unittest.main()
