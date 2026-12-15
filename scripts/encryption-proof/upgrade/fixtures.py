"""Create the legacy review pair and the outgoing requests that survive the upgrade."""
import hashlib
import json
import secrets
import subprocess
import uuid
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone

from sandbox import ROOT, check, helpers, operation

ALICE, BOB = MEMBERS = ("alice", "bob")
NAMES = {ALICE: "Aster", BOB: "Juniper"}
LAUNCH = "identity:launch"
PROFILE = "identity:update_own_profile"
PREVIEW = "pairing:preview_pairing_invite"
ACCEPT = "pairing:accept_pairing_invite"
NOTE = "stories:set_note"
CHAT = "threads:create_couple_thread_with_message"
RESERVE = "media:create_pending_media_upload"
FINALIZE = "media:finalize_media_upload"
POST = "stories:post_story"
SIGN = "media:get_media_signed_url"


def profile(who):
    return {"p_display_name": NAMES[who], "p_profile_photo_asset_id": None}


@dataclass(frozen=True)
class Picture:
    data: bytes
    width: int
    height: int


def stage_media(db):
    script = ("import {REVIEW_DEMO_MEDIA as media} from './convex/lib/reviewDemoMedia.ts'; "
              "console.log(JSON.stringify(media))")
    files = json.loads(subprocess.run(["bun", "-e", script], cwd=db.backend, env=db.env,
                                      capture_output=True, check=True, timeout=10).stdout)
    urls = db.operator("review:generate_review_demo_upload_urls", {"p_count": len(files)})
    check(len(files) == len(urls) == 9, "expected all demo media")
    media = {}
    picture = None
    for (key, meta), url in zip(files.items(), urls):
        path = (ROOT / meta["path"]).resolve()
        check(path.is_relative_to(ROOT / "scripts/assets/app-store"), "unexpected fixture")
        data = path.read_bytes()
        check(hashlib.sha256(data).hexdigest() == meta["sha256"], "demo fixture integrity")
        media[key] = json.loads(db.file(url, data, meta["contentType"]))["storageId"]
        if key == "beach_ice_cream":
            picture = Picture(data, meta["width"], meta["height"])
    check(picture, "missing synthetic JPEG")
    db.operator("review:stage_review_demo_media", {"p_slot": 1, "p_media": media})
    return picture


def story_requests(db, who, couple_id, picture):
    # 1.0 assigns asset IDs offline and uses uppercase UUIDs on the wire.
    parent = {"p_reserved_parent_kind": "story", "p_reserved_parent_id": str(uuid.uuid4()).upper(),
              "p_upload_purpose": "story_photo", "p_media_type": "image"}
    asset = str(uuid.uuid4())
    request = {**parent, **operation(8), "p_media_asset_id": asset.upper(), "p_couple_id": couple_id.upper(),
               "p_file_extension": "jpg", "p_accessibility_text": "Synthetic beach dessert"}
    [row] = db.mutate(who, RESERVE, request)
    check(row["media_asset_id"] == asset and row["upload_status"] == "pending", "pending client allocation")
    storage = json.loads(db.file(row["upload_url"], picture.data, "image/jpeg"))["storageId"]
    return {
        RESERVE: request,
        FINALIZE: {
            **parent, **operation(9), "p_media_asset_id": asset.upper(),
            "p_reserved_by_client_operation_id": request["p_client_operation_id"],
            "p_bucket": row["bucket"], "p_storage_path": row["storage_path"], "p_storage_id": storage,
            "p_mime_type": "image/jpeg", "p_byte_size": len(picture.data),
            "p_sha256_hex": hashlib.sha256(picture.data).hexdigest(),
            "p_width": picture.width, "p_height": picture.height,
        },
        POST: {**operation(10), "p_story_id": parent["p_reserved_parent_id"],
               "p_media_asset_id": asset.upper(), "p_caption": "Semaphore at the pier"},
    }


class LegacyPair:
    def __init__(self, db, tickets):
        self.db = db
        for who, token in zip(MEMBERS, tickets):
            db.people[who] = {"token": token}
            db.people[who]["id"] = db.mutate(who, LAUNCH)["profile"]["user_id"]
            db.mutate(who, "identity:complete_profile_onboarding", {"p_time_zone_id": "Europe/Oslo"})
            [reply] = db.mutate(who, PROFILE, profile(who))
            check(reply["display_name"] == NAMES[who], "baseline profile update")
        self.ids = {who: db.people[who]["id"] for who in MEMBERS}
        check(len(set(self.ids.values())) == 2, "two separate profiles")
        db.operator("review:register_review_demo_partner",
                    {"p_user_id": self.ids[ALICE], "p_slot": 1, "p_display_name": NAMES[ALICE]})
        self.picture = stage_media(db)
        self.invite = {"p_invite_code": "".join(secrets.choice("0123456789ABCDEFGHJKMNPQRSTVWXYZ") for _ in range(6))}
        db.operator("review:issue_review_access_code",
                    {"p_code": self.invite["p_invite_code"], "p_seeded_partner_user_id": self.ids[ALICE]})
        self.preview = db.mutate(BOB, PREVIEW, self.invite)
        check(self.preview[0]["inviter_display_name"] == NAMES[ALICE] and
              set(self.preview[0]["first_day_gifts"]) == {"answer", "drawing"}, "legacy demo preview")
        self.join = {**self.invite, **operation(4)}
        self.joined = db.mutate(BOB, ACCEPT, self.join)
        self.couple = self.joined["couple_id"]
        check(self.couple and self.joined["refusal"] is None, "legacy review pairing")
        [access] = db.query(BOB, "access:get_access_snapshot")
        check(access["couple_entitlement"]["is_entitled"] is False, "legacy review paywall")
        db.operator("entitlementGrants:create_entitlement_grant", {
            "p_user_id": self.ids[ALICE], "p_grant_kind": "test", "p_reason": "synthetic local upgrade",
            "p_granted_by": "scripts/encryption-proof/upgrade",
            "p_expires_at": helpers["iso"](datetime.now(timezone.utc) + timedelta(days=1)),
        })

        self.note = {"p_text": "The harbor is quiet", **operation(5)}
        self.saved = db.mutate(BOB, NOTE, self.note)
        self.message = {"p_body": "Catch the later ferry", "p_couple_id": self.couple.upper(), **operation(6)}
        [self.chat] = db.mutate(ALICE, CHAT, self.message)
        self.upload = story_requests(db, ALICE, self.couple, self.picture)
        self.finished = db.mutate(ALICE, FINALIZE, self.upload[FINALIZE])
        self.posted = db.mutate(ALICE, POST, self.upload[POST])
        check(self.finished[0]["upload_status"] == "finalized" and
              self.posted["caption"] == self.upload[POST]["p_caption"], "baseline photo")
        self.queued = story_requests(db, BOB, self.couple, self.picture)
        self.download = {"p_media_asset_id": self.upload[RESERVE]["p_media_asset_id"], "p_expires_in_seconds": 600}
        self.link = self.signed_photo()

    def signed_photo(self):
        [link] = self.db.mutate(BOB, SIGN, self.download)
        check(self.db.file(link["signed_url"]) == self.picture.data, "signed JPEG response")
        return link["signed_url"]
