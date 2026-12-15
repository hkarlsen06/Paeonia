"""Compare actual stored rows and file bytes across the in-place upgrade."""
import hashlib
import json
import zipfile

from fixtures import ALICE, BOB, FINALIZE, MEMBERS, NAMES, RESERVE
from sandbox import check

TABLES = (
    "users", "profiles", "couples", "couple_members", "couple_notes", "thread_messages", "stories", "media_assets",
    "client_operations", "review_access_sessions", "review_access_codes", "daily_question_answers", "memories",
    "letters", "countdowns", "latest_partner_locations",
)


def rows(archive, table):
    suffix = f"/{table}/documents.jsonl"
    [name] = [name for name in archive.namelist() if ("/" + name).endswith(suffix)]
    return sorted((json.loads(line) for line in archive.read(name).splitlines()), key=lambda row: row["_id"])


def enrollment(archive, tables, owners, imported):
    accounts = rows(archive, "encryption_accounts")
    check(len(accounts) == len(owners) and {r["user_id"] for r in accounts} == owners, "enrollment scope")
    phase = "complete" if imported else "offered"
    check(all(r.get("import_phase") == phase and "import_progress" not in r and
              bool(r.get("import_revision")) == imported for r in accounts), "owner import state")
    check(not tables["latest_partner_locations"] and
          all(not r["is_enabled"] for r in rows(archive, "location_sharing_preferences")), "location retirement")
    # Only the enrolling owner's receipt payloads are retired in the first transaction.
    receipts = [r for r in tables["client_operations"] if r["user_id"] in owners]
    check({r["user_id"] for r in receipts} == owners and all(
        r["request_hash"] == "retired" and "stored_response" not in r and "response_hash" not in r
        for r in receipts
    ), "old operation replies retired")


def sealed(row, field, author, audience="s"):
    check(row.get(field, "").startswith(f"p1.i{audience}.{author}."), "missing imported " + field)


def imported_rows(pair, tables, story, media, picture):
    for profile in tables["profiles"]:
        check("display_name" not in profile and profile.get("name_revision"), "plaintext profile")
        sealed(profile, "sealed_display_name", profile["user_id"], "p")
    for note in tables["couple_notes"]:
        sealed(note, "text", note["user_id"])
    for message in tables["thread_messages"]:
        check("body" not in message and message.get("body_revision"), "plaintext chat")
        sealed(message, "sealed_body", message["sender_user_id"])
    sealed(story, "caption", pair.ids[ALICE])
    sealed(media, "encrypted_descriptor", pair.ids[ALICE])
    sealed(media, "accessibility_text", pair.ids[ALICE], "g")
    check(media["mime_type"] == "application/octet-stream" and "width" not in media and "height" not in media,
          "unprotected JPEG metadata")
    check(len(picture) == media["byte_size"] and pair.picture.data not in picture and
          hashlib.sha256(picture).hexdigest() == media["sha256"], "protected JPEG bytes")


def snapshot(pair, label, *, enrolled=(), imported=False):
    markers = [pair.posted["caption"], pair.message["p_body"], pair.note["p_text"]]
    target = pair.db.snapshot(label, [marker.encode() for marker in markers] if imported else [])
    with zipfile.ZipFile(target) as archive:
        tables = {table: rows(archive, table) for table in TABLES}
        check(not rows(archive, "user_devices"), "unexpected push devices")
        check({u["id"]: u["accepted_terms_version"] for u in tables["users"]} ==
              {pair.ids[who]: "2026-11-23" for who in MEMBERS}, "original terms")
        check({r["user_id"] for r in tables["profiles"]} == set(pair.ids.values()), "original owners")
        check(len(tables["review_access_sessions"]) == 1 and len(tables["review_access_codes"]) == 1 and
              tables["review_access_codes"][0]["redemption_count"] == 1, "single demo redemption")
        [story] = [r for r in tables["stories"] if r["id"] == pair.posted["id"]]
        [media] = [r for r in tables["media_assets"] if r["id"] == pair.posted["media_asset_id"]]
        check(story["media_asset_id"] == media["id"] and media["upload_status"] == "finalized" and
              story["author_user_id"] == media["owner_user_id"] == pair.ids[ALICE], "original story and owner")
        [pending] = [r for r in tables["media_assets"] if r["id"] == pair.queued[RESERVE]["p_media_asset_id"].lower()]
        check(pending["upload_status"] == "pending" and pending["owner_user_id"] == pair.ids[BOB], "pending unchanged")
        [message] = [r for r in tables["thread_messages"] if r["id"] == pair.chat["message_id"]]
        check(message["sender_user_id"] == pair.ids[ALICE] and message["thread_id"] == pair.chat["thread_id"],
              "original thread and author")
        notes = {r["user_id"]: r["text"] for r in tables["couple_notes"]}
        check(set(notes) == set(pair.ids.values()), "both notes present")
        if enrolled:
            enrollment(archive, tables, {pair.ids[who] for who in enrolled}, imported)

        # The demo seed and queued upload reuse the fixture. Follow this asset's storage ID.
        original = pair.upload[FINALIZE]["p_storage_id"]
        [blob] = [name for name in archive.namelist() if media["storage_id"] in name]
        picture = archive.read(blob)
        if imported:
            check(media["storage_id"] != original and all(original not in name for name in archive.namelist()),
                  "unreferenced story source still stored")
            check(not rows(archive, "legacy_media_uploads"), "unfinished media transfer")
            imported_rows(pair, tables, story, media, picture)
        else:
            check({r["user_id"]: r["display_name"] for r in tables["profiles"]} ==
                  {pair.ids[who]: NAMES[who] for who in MEMBERS}, "two source names")
            check(notes[pair.ids[BOB]] == pair.note["p_text"], "source note")
            check(message["body"] == pair.message["p_body"], "source chat")
            check(story["caption"] == pair.posted["caption"], "source story")
            check(media["accessibility_text"] == pair.upload[RESERVE]["p_accessibility_text"], "source JPEG metadata")
            check(media["storage_id"] == original and picture == pair.picture.data, "source JPEG bytes")
    target.unlink()
    return tables
