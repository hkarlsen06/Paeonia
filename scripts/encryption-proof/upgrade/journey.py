"""Replay the original wire requests on either side of both enrollment boundaries."""
import base64
import json
import runpy
import signal
from datetime import datetime, timedelta, timezone

from fixtures import (
    ACCEPT, ALICE, BOB, CHAT, FINALIZE, LAUNCH, MEMBERS, NAMES, NOTE, POST, PREVIEW, PROFILE,
    RESERVE, SIGN, LegacyPair, profile,
)
from sandbox import PROOFS, WORK, check, operation
from snapshots import snapshot


def legacy_read(pair, who, latest, *, withheld=False):
    db = pair.db
    peer = BOB if who == ALICE else ALICE
    launch = db.mutate(who, LAUNCH)
    relationship = launch["access"]["relationship_state"]
    check(relationship["couple_id"] == pair.couple and relationship["partner_user_id"] == pair.ids[peer],
          "same partner and pair")
    check(launch["profile"]["display_name"] == (None if withheld else NAMES[who]) and
          relationship["partner_account_name"] == (None if withheld else NAMES[peer]), "name visibility")
    page = db.query(who, "stories:get_stories")
    check(page["couple_id"] == pair.couple, "same story collection")
    [note] = [row for row in page["notes"] if row["user_id"] == pair.ids[BOB]]
    [story] = [row for row in page["stories"] if row["id"] == pair.posted["id"]]
    check(note["text"] == (None if withheld else pair.note["p_text"]), "note visibility")
    check(story["caption"] == (None if withheld else pair.posted["caption"]) and
          story["accessibility_text"] == (None if withheld else pair.upload[RESERVE]["p_accessibility_text"]),
          "story visibility")
    thread = pair.chat["thread_id"]
    results = db.query(who, "threads:get_thread_messages", {"p_limit": 50, "p_thread_id": thread})
    [message] = [row for row in results["messages"] if row["message_id"] == pair.chat["message_id"]]
    summaries = db.query(who, "threads:get_conversation_threads")
    [summary] = [row for row in summaries if row["thread_id"] == thread]
    check(message["body"] == (None if withheld else pair.message["p_body"]), "message visibility")
    check(summary["last_message_body"] == (None if withheld else latest), "thread preview visibility")
    if withheld:
        check(all(row["body"] is None for row in results["messages"]) and
              all(row["text"] is None for row in page["notes"]), "all demo copies withheld")
    return page, results, summaries


def directory(pair, enrolled, *, imported=False):
    for who, peer in ((ALICE, BOB), (BOB, ALICE)):
        state = pair.db.query(who, "encryption:directory_state")
        check(state["couple_id"] == pair.couple, "original relationship")
        for member, account in [(who, state["account"]), (peer, state["partner"])]:
            count = int(member in enrolled)
            check(account["user_id"] == pair.ids[member] and
                  len(account["accounts"]) == len(account["devices"]) == count, "unexpected vault or device")
            check(bool(account.get("import_revision")) == imported, "import receipt")
        phase = "offered" if who in enrolled and not imported else None
        check(state["account"].get("import_phase") == phase and
              "import_phase" not in state["partner"], "private import choice")
        if len(enrolled) == 2:
            [epoch] = state["epochs"]
            check(epoch["accepted_by"] and epoch["couple_id"] == pair.couple, "approved pair")
        else:
            check(not state["epochs"], "premature relationship key")


def replay(pair):
    db = pair.db
    check(db.mutate(BOB, PREVIEW, pair.invite) == pair.preview, "legacy review preview")
    check(db.mutate(BOB, ACCEPT, pair.join) == pair.joined, "review replay")
    check(db.mutate(BOB, ACCEPT, {**pair.invite, **operation(12)}) == pair.joined, "review rejoin")
    check(db.mutate(BOB, NOTE, pair.note) == pair.saved, "legacy note replay")
    check(db.mutate(ALICE, CHAT, pair.message) == [pair.chat], "legacy chat replay")
    [row] = db.mutate(ALICE, RESERVE, pair.upload[RESERVE])
    check(row["upload_status"] == "finalized" and "upload_url" not in row, "finalized reservation replay")
    check(db.mutate(ALICE, FINALIZE, pair.upload[FINALIZE]) == pair.finished, "legacy finalization replay")
    check(db.mutate(ALICE, POST, pair.upload[POST]) == pair.posted, "legacy story replay")
    [row] = db.mutate(BOB, RESERVE, pair.queued[RESERVE])
    check(row["upload_status"] == "pending" and row["upload_url"] and
          row["media_asset_id"] == pair.queued[RESERVE]["p_media_asset_id"].lower(), "pending upload resumed")
    check(db.file(pair.link) == pair.picture.data, "pre-upgrade signed download")
    return pair.signed_photo()


def legacy_writes(pair):
    db = pair.db
    [updated] = db.mutate(ALICE, PROFILE, profile(ALICE))
    check(updated["display_name"] == NAMES[ALICE], "new legacy name write")
    other = {"p_text": "Keep the map", **operation(13)}
    check(db.mutate(ALICE, NOTE, other)["text"] == other["p_text"], "new legacy note write")
    reply = {"p_body": "At the pier", "p_couple_id": pair.couple.upper(), **operation(14)}
    [message] = db.mutate(BOB, CHAT, reply)
    check(message["thread_id"] == pair.chat["thread_id"], "new legacy reply")
    for who in MEMBERS:
        legacy_read(pair, who, reply["p_body"])


def protected(pair, enrolled, link):
    db = pair.db
    directory(pair, enrolled)
    for who in MEMBERS:
        legacy_read(pair, who, None, withheld=True)
        db.refuse(who, PROFILE, profile(who))
        db.refuse(who, NOTE, {"p_text": "new note", **operation(21)})
        db.refuse(who, CHAT, {"p_body": "new chat", "p_couple_id": pair.couple, **operation(22)})
        db.refuse(who, SIGN, pair.download)
    db.refuse(BOB, NOTE, pair.note)
    db.refuse(ALICE, CHAT, pair.message)
    for who, requests in [(ALICE, pair.upload), (BOB, pair.queued)]:
        for endpoint, request in requests.items():
            db.refuse(who, endpoint, request)
    db.refuse(BOB, ACCEPT, {**pair.invite, **operation(24)})
    check(db.mutate(BOB, PREVIEW, pair.invite)[0]["inviter_display_name"] is None, "review preview privacy")
    for url in (pair.link, link):
        db.file(url, revoked=True)


def baseline(db, tickets):
    pair = LegacyPair(db, tickets)
    responses = {who: legacy_read(pair, who, pair.message["p_body"]) for who in MEMBERS}
    return pair, responses, snapshot(pair, "baseline")


def native_configuration(pair, clerk, fixture, inputs):
    # The build can take longer than the first test login lasts. Renew the
    # two synthetic logins only once the simulator has opened its pipe.
    db = pair.db
    check(db.local(), "local simulator backend")
    tickets = clerk.tickets()
    check(len(tickets) == len(MEMBERS), "two test logins required")
    for who, ticket in zip(MEMBERS, tickets):
        db.people[who]["token"] = ticket
    directory(pair, MEMBERS)
    config = {**inputs, "host": db.url}
    for who, name in zip(MEMBERS, ("first", "second")):
        config[name] = {**db.people[who], **fixture(db.root, pair.ids[who], name)}
    return json.dumps(config, separators=(",", ":")).encode() + b"\n"


def native_import(pair, clerk, inputs):
    app = runpy.run_path(str(PROOFS / "app-live"))
    signal.signal(signal.SIGALRM, app["stop"])
    signal.signal(signal.SIGTERM, app["stop"])
    app["handoff"](WORK.parent / "app-upgrade", "EncryptedUpgradeJourneyTests",
                   lambda: native_configuration(pair, clerk, app["fixture"], inputs))
    check(pair.db.local(), "simulator instance changed")
    print("Simulator imported both owners and reopened the upgraded content", flush=True)


def check_retirement(db):
    """The first scan and its scheduled page must finish on the upgraded database."""
    def scan():
        # A replayed time must not backdate the transition.
        db.operator("streaks:detect_streak_breaks", {"p_now": "2000-01-01T00:00:00.000Z"})

    def retirement():
        records = json.loads(db.cli("data", "streak_rest_retirement", "--format", "jsonArray", "--limit", "2"))
        check(len(records) == 1, "expected one streak transition")
        return records[0]

    scan()
    db.wait_for(lambda: "pending_refresh" not in retirement(), "streak deadline refresh")
    row = retirement()
    check("failed_refresh_pass" not in row, "incomplete streak deadline refresh")
    created = datetime.fromtimestamp(row["_creationTime"] / 1000, timezone(timedelta(hours=14)))
    check(row["retired_on"] == (created.date() + timedelta(days=1)).isoformat(), "streak transition date")
    scan()
    check(retirement() == row, "repeated scan changed the streak transition")
    print("Verified the first streak cutoff, scheduled refresh and repeated scan", flush=True)


def upgraded(pair, responses, before, *, simulator_clerk=None):
    db = pair.db
    after = snapshot(pair, "upgraded")
    for table, values in before.items():
        check(after[table] == values, "in-place upgrade changed " + table)
    check_retirement(db)
    directory(pair, ())
    for who in MEMBERS:
        check(legacy_read(pair, who, pair.message["p_body"]) == responses[who], "changed legacy response")
    link = replay(pair)
    legacy_writes(pair)
    print(f"Preserved {len(before)} tables, legacy payloads, queued uploads and signed links", flush=True)

    db.proof("setup-first")
    protected(pair, (ALICE,), link)
    snapshot(pair, "first", enrolled=(ALICE,))
    print("First vault closed old reads, writes, replays and links for both members", flush=True)

    db.proof("setup")
    db.proof("authorize-live")
    protected(pair, MEMBERS, link)
    snapshot(pair, "verified", enrolled=MEMBERS)
    print("Both verified owners retained the original data and separate import offers", flush=True)

    inputs = {
        "marker": pair.posted["caption"], "frame": base64.b64encode(pair.picture.data).decode(),
        "upgrade": {"thread": pair.chat["thread_id"], "message": pair.chat["message_id"],
                    "story": pair.posted["id"], "media": pair.posted["media_asset_id"]},
    }
    if simulator_clerk:
        native_import(pair, simulator_clerk, inputs)
    else:
        db.proof("upgrade-import", **inputs)
    directory(pair, MEMBERS, imported=True)
    db.proof("upgrade-reopen", **inputs)
    for url in (pair.link, link):
        db.file(url, revoked=True)
    for who in MEMBERS:
        db.refuse(who, PROFILE, profile(who))
        db.refuse(who, NOTE, {"p_text": "old client", **operation(25)})
    snapshot(pair, "imported", enrolled=MEMBERS, imported=True)
    print("Both owners imported and reopened protected history. The original links remain closed.", flush=True)
