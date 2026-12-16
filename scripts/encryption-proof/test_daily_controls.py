"""The simulator export must match the chosen pairing route, prompt and both authors."""
import base64
import json
from pathlib import Path
import runpy
import unittest

journey = runpy.run_path(str(Path(__file__).with_name("app-live")))
check = journey["check_daily"]


class InvitationControls(unittest.TestCase):
    def test_missing_proof_or_wrong_route_cannot_pass(self):
        check_invite = journey["check_invitation"]
        wraps = dict(creator="a", recipient="b", creatorHash="c", recipientHash="d")
        epoch = dict(generation=1, predecessor="-", accepted_by="device", acceptance="signature", ended_at="end")
        secret = {}
        invite = dict(id="invite", created_by_user_id="a", accepted_by_user_id="b")
        tables = dict(encryption_epochs=[epoch], pairing_invite_secrets=[secret], pairing_invites=[invite],
                      partner_check_choices=[], typed_invite_locators=[])

        def verify(automatic, handoff_code=False):
            epoch["envelope"] = base64.b64encode(json.dumps(wraps).encode()).decode()
            check_invite(tables.__getitem__, automatic, handoff_code)

        epoch["creator_id"] = "a"
        verify(None)
        with self.assertRaises(ValueError):
            verify(None, True)
        tables["typed_invite_locators"].append(dict(invite_id="invite"))
        verify(None, True)
        with self.assertRaises(ValueError):
            verify(None)
        tables["typed_invite_locators"].clear()
        with self.assertRaises(ValueError):
            verify("link")
        tables["partner_check_choices"].append(dict(id="active"))
        with self.assertRaises(ValueError):
            verify(None)
        tables["partner_check_choices"].clear()
        epoch["creator_id"] = "b"
        with self.assertRaises(ValueError):
            verify("link")
        wraps["inviteProof"] = base64.b64encode(bytes(32)).decode()
        verify("link")
        secret["private_pair"] = "still-live"
        with self.assertRaises(ValueError):
            verify("link")
        secret.clear()
        with self.assertRaises(ValueError):
            verify("typed")
        locator = dict(invite_id="invite")
        tables["typed_invite_locators"].append(locator)
        verify("typed")
        with self.assertRaises(ValueError):
            verify("link")
        locator["slot"] = dict(id="active")
        with self.assertRaises(ValueError):
            verify("typed")
        del locator["slot"]
        locator["invite_id"] = "other"
        with self.assertRaises(ValueError):
            verify("typed")
        tables["typed_invite_locators"].clear()
        epoch["creator_id"] = "a"
        with self.assertRaises(ValueError):
            verify(None)


def fixture(*kinds):
    tables = {
        "daily_question_instances": [{"id": "day", "couple_id": "pair", "question_version_id": "q"}],
        "question_answer_kinds": [{"question_version_id": "q", "answer_kind": k} for k in kinds],
        "daily_question_answers": [], "daily_answer_media": [],
        "daily_answer_text": [], "daily_answer_partner_choice": [], "daily_answer_option_choice": [],
        "media_assets": [dict(id=str(i), upload_purpose=p, encrypted_descriptor="p1.s.file")
                         for i, p in enumerate(["profile_photo", "profile_photo", "story_photo"])],
    }
    for user in ("first", "second"):
        answer = dict(user_id=user, instance_id="day", id="answer" + user, answer_revision="operation" + user)
        for kind in kinds:
            if kind in ("photo", "voice"):
                answer.update(media_accessibility_text="p1.g.description")
                asset = dict(id="file" + user, owner_user_id=user, couple_id="pair", reserved_parent_id=answer["id"],
                             reserved_parent_kind="daily_answer_media", encrypted_descriptor="p1.g.media",
                             media_type="image" if kind == "photo" else "voice",
                             upload_purpose="daily_answer_media" if kind == "photo" else "voice_note")
                tables["media_assets"].append(asset)
                tables["daily_answer_media"].append(dict(answer_id=answer["id"], media_asset_id=asset["id"], sort_order=1))
            else:
                field = "option_choice" if kind == "either_or" else kind
                answer["sealed_" + field] = "p1.g.answer"
        tables["daily_question_answers"].append(answer)
    return tables


class DailyControls(unittest.TestCase):
    def test_all_catalog_combinations(self):
        for kind in ("voice", "photo", "partner_choice", "either_or", "text"):
            for kinds in ((kind,), (kind, "text")):
                if kinds.count("text") == 2:
                    continue
                self.assertEqual(check(fixture(*kinds).__getitem__, kinds), "+".join(sorted(kinds)))

    def test_unsealed_wrong_or_missing_parts_fail(self):
        for table, change in [
            ("daily_question_answers", dict(user_id="first")),
            ("daily_question_answers", dict(instance_id="other")),
            ("daily_question_answers", dict(sealed_partner_choice="p1.g.unexpected")),
            ("daily_question_answers", dict(media_accessibility_text="open")),
            ("daily_question_answers", dict(sealed_text="p1.s.text")),
            ("daily_answer_media", dict(sort_order=0)),
            ("daily_answer_media", dict(media_asset_id="filefirst")),
            ("media_assets", dict(owner_user_id="first")),
            ("media_assets", dict(couple_id="other")),
            ("media_assets", dict(upload_purpose="daily_answer_media")),
            ("media_assets", dict(reserved_parent_id="wrong")),
            ("media_assets", dict(accessibility_text="open")),
            ("media_assets", dict(encrypted_descriptor="p1.s.not-gated")),
        ]:
            with self.subTest(table=table, field=next(iter(change))):
                rows = fixture("voice", "text")
                rows[table][-1].update(change)
                with self.assertRaises(ValueError):
                    check(rows.__getitem__)

    def test_legacy_plaintext_and_missing_media_fail(self):
        rows = fixture("photo")
        rows["daily_answer_text"].append(dict(text="unexpected"))
        with self.assertRaises(ValueError):
            check(rows.__getitem__)
        rows = fixture("photo")
        rows["daily_answer_media"].clear()
        with self.assertRaises(ValueError):
            check(rows.__getitem__)


if __name__ == "__main__":
    unittest.main()
