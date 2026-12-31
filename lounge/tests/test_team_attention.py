"""ML06.1: an unresolved promise is suggested once, from the latest ledger, and nothing runs because of it."""

import json
import os
import socket
import subprocess
import sys
import tempfile
from pathlib import Path

import pytest
from cottage.core import Core, canonical, stamp, uid
from lounge import notify_policy
from lounge.executor import tick
from lounge.runner import handle, resolve, seed
from lounge.scenes import SCENES

RULES = dict(confirmed=True, version=1, sources=["calendar"])
PERSON = "나"


@pytest.fixture(params=["ref", "rust"])
def c(request, tmp_path):
    c = Core(tmp_path / "lounge.db", request.param)
    seed(c)
    return c


def suggested(c):
    return [
        f["body"]
        for f in c.next_bridge(0, 100000)
        if f["type"] == "card" and str(f["body"].get("id", "")).startswith("suggest-")
    ]


def effects(c):
    """What could only come from acting: requests, decisions, receipts and the person's own rule."""
    return [
        c.q(f"SELECT count(*) FROM {t}")[0][0]
        for t in ("approval_requests", "approval_decisions", "receipts")
    ] + [len(notify_policy.versions(c, PERSON))]


def request_of(c, event_id):
    return [
        r
        for r in c.trace(event_id)["approval_requests"]
        if not c.data("SELECT data FROM approval_decisions WHERE id=?", r["id"])
    ][-1]


def decide(c, e, **kw):
    return notify_policy.attention(c, PERSON, e, kw.pop("rules", RULES), **kw)


def test_team_attention(c):
    a = handle(c, SCENES["promise_17"], "replay")
    before = effects(c)
    # The same evidence a hundred times: one suggestion, and nothing acts on it.
    seen = [decide(c, a)["decision"] for _ in range(100)]
    assert seen.count("propose") == 1 and set(seen) == {"propose", "silent"}
    assert len(suggested(c)) == 1
    assert suggested(c)[0]["question"].endswith("Nothing runs until you ask.")
    assert effects(c) == before

    first = suggested(c)[0]["id"]
    # An important correction is suggested again, once.
    b = handle(c, SCENES["promise_18"], "replay")
    before = effects(c)
    again = [decide(c, b)["decision"] for _ in range(100)]
    assert again.count("propose") == 1 and len(suggested(c)) == 1
    second = suggested(c)[0]["id"]
    assert first != second and closed(c) == [first]
    # The older revision is never suggested again once a newer one stands.
    assert decide(c, a)["reason"] == "superseded"
    assert effects(c) == before

    # Handled work is never suggested: approved and confirmed by its receipt.
    resolve(c, request_of(c, b["id"]), "approve")
    tick(c, notify_policy.stamp(seconds=11))
    assert [decide(c, b)["decision"] for _ in range(100)] == ["silent"] * 100
    assert decide(c, b)["reason"] == "settled" and not suggested(c)
    assert closed(c) == [first, second]


def test_quiet_states_and_consent(c):
    a = handle(c, SCENES["promise_17"], "replay")
    before = effects(c)
    # Focus holds it; a source the room did not allow or a rule not yet confirmed never suggests.
    assert decide(c, a, focused=True)["decision"] == "hold"
    assert decide(c, a, rules=dict(RULES, sources=["mail"]))["decision"] == "silent"
    assert decide(c, a, rules=dict(RULES, confirmed=False))["decision"] == "ask"
    for text, outcome in (
        ("감사합니다", "silent"),
        ("완료했습니다", "silent"),
        ("Done!", "silent"),
        ("The report is finished.", "silent"),
        ("나중에 볼게요", "hold"),
    ):
        said = dict(a, payload=dict(a["payload"], text=text))
        assert decide(c, said)["decision"] == outcome
    # A suggested change to the person's own rule asks for consent and saves nothing.
    change = dict(a, payload=dict(a["payload"], notify_policy=dict(max_per_day=1)))
    assert decide(c, change) == dict(
        decision="ask", reason="consent", object_key=decide(c, change)["object_key"]
    )
    assert not suggested(c) and effects(c) == before
    # After focus the same evidence is suggested once.
    assert decide(c, a)["decision"] == "propose" and len(suggested(c)) == 1


def test_the_offer_snapshot_is_not_the_ledger(c):
    a = handle(c, SCENES["promise_17"], "replay")
    resolve(c, request_of(c, a["id"]), "approve")
    tick(c, notify_policy.stamp(seconds=11))
    # A HandoffV1 packet lists what was open when it was offered. The ledger decides what is open now.
    snapshot = dict(
        a, payload=dict(a["payload"], open_items=[dict(id=a["id"], state="open")])
    )
    assert decide(c, snapshot) == dict(
        decision="silent", reason="settled", object_key=decide(c, a)["object_key"]
    )
    assert not suggested(c)


def test_only_the_ledgers_allowed_source_is_suggested(c):
    """The ledger's own source must be the one passed and be named in the room's list of sources."""
    a = handle(c, SCENES["promise_17"], "replay")
    before = effects(c)
    relabelled = dict(a, source="mail")
    for evidence, rules in (
        (relabelled, dict(RULES, sources=["mail"])),
        (relabelled, RULES),
        (dict(a, source=None), dict(RULES, sources=[None])),
        (a, dict(RULES, sources="other_calendar_data")),
        (a, dict(RULES, sources="calendar")),
        (a, dict(RULES, sources=[["calendar"]])),
        (a, dict(RULES, sources={"calendar": True})),
    ):
        got = decide(c, evidence, rules=rules)
        assert got["decision"] == "silent" and got["reason"] == "not_allowed", rules
    assert not suggested(c) and effects(c) == before
    assert not c.q(
        "SELECT count(*) FROM store_items WHERE ns=?", notify_policy.SUGGESTIONS
    )[0][0]
    # The ledger's own source, allowed by the list, is suggested once as before.
    assert decide(c, a)["decision"] == "propose" and len(suggested(c)) == 1


def test_what_is_shown_held_or_asked_comes_from_the_ledger(c, tmp_path):
    """Another title passed in is never shown, and a saved later or rule change holds or asks even when left out."""
    a = handle(c, SCENES["promise_17"], "replay")
    before = effects(c)
    assert decide(c, dict(a, id="not-in-this-ledger"))["reason"] == "not_allowed"
    assert decide(c, dict(a, subject="UNRELATED EXAMPLE"))["decision"] == "propose"
    (card,) = suggested(c)
    assert card["title"] == "Still open: " + c.get("events", a["id"])["subject"]
    assert "UNRELATED" not in canonical(card)
    assert effects(c) == before

    assert len(suggested(c)) == 1 and effects(c) == before

    raw = SCENES["promise_17"]
    for name, extra, field, outcome in (
        ("later", dict(text="나중에 볼게요"), "text", ("hold", "later")),
        ("thanks", dict(text="감사합니다"), "text", ("silent", "thanks")),
        ("change", dict(notify_policy=dict(max_per_day=1)), "notify_policy", ("ask", "consent")),
    ):
        other = Core(tmp_path / f"{name}.db", c.backend)
        seed(other)
        _, saved = other.ingest(dict(raw, payload=dict(raw["payload"], **extra)))
        start = effects(other)
        bare = dict(saved, payload={k: v for k, v in saved["payload"].items() if k != field})
        got = notify_policy.attention(other, PERSON, bare, RULES)
        assert (got["decision"], got["reason"]) == outcome, name
        assert not suggested(other) and effects(other) == start, name


def lounge(home, backend, *args):
    env = dict(os.environ, LOUNGE_HOME=str(home))
    env.pop("LOUNGE_REF", None)
    if backend == "ref":
        env["LOUNGE_REF"] = "1"
    return subprocess.run(
        [sys.executable, "-m", "lounge.cli", *args], env=env, capture_output=True, text=True
    )


def cards_after(path, after):
    """The suggestion cards a Mac that last saw after_seq receives on connecting, with their sequence numbers."""
    with socket.socket(socket.AF_UNIX) as client:
        client.settimeout(1.5)
        client.connect(str(path))
        hello = dict(v=1, id=uid(), ts=stamp(), type="hello", body=dict(after_seq=after))
        client.sendall((canonical(hello) + "\n").encode())
        got = []
        with client.makefile("rb") as stream:
            try:
                while line := stream.readline():
                    f = json.loads(line)
                    if f["type"] == "card" and f["body"]["id"].startswith("suggest-"):
                        got.append((f["seq"], f["body"]))
            except (socket.timeout, TimeoutError):
                pass
    return got


@pytest.mark.parametrize("backend", ["ref", "rust"])
def test_the_suggest_command_reaches_the_mac_bridge_once(backend):
    """Run as a command with every input explicit: one card on the bridge, none for what is held, none again."""
    from test_bridge import host_ready

    with tempfile.TemporaryDirectory(dir="/tmp") as d:
        home = Path(d)
        c = Core(home / "lounge.db", backend)
        seed(c)
        a = handle(c, SCENES["promise_17"], "replay")
        before = effects(c)
        (home / "rules.json").write_text(json.dumps(RULES))
        (home / "draft.json").write_text(json.dumps(dict(RULES, confirmed=False)))

        def run(*args):
            out = lounge(home, backend, "suggest", *args)
            assert out.returncode == 0, out.stderr
            return json.loads(out.stdout)

        rule = ("--rules", str(home / "rules.json"))
        draft = ("--rules", str(home / "draft.json"))
        person = ("--person", PERSON)
        off, on = ("--focus", "off"), ("--focus", "on")
        assert run(a["id"], *draft, *person, *off)["reason"] == "room_rules"
        assert run(a["id"], *rule, *person, *on)["decision"] == "hold"
        assert run("no-such-event", *rule, *person, *off)["reason"] == "not_found"
        # Nothing is assumed: without the rule, the person or the focus state the command refuses.
        for args in ((*person, *off), (*rule, *off), (*rule, *person)):
            assert lounge(home, backend, "suggest", a["id"], *args).returncode == 2
        assert not suggested(Core(home / "lounge.db", backend))

        assert run(a["id"], *rule, *person, *off)["decision"] == "propose"
        assert run(a["id"], *rule, *person, *off)["reason"] == "duplicate"
        again = Core(home / "lounge.db", backend)
        assert len(suggested(again)) == 1 and effects(again) == before

        host = subprocess.Popen(
            [sys.executable, "-m", "lounge.cli", "daemon"],
            env=dict(os.environ, LOUNGE_HOME=d, LOUNGE_REF="1"),
        )
        try:
            path = home / "cottaged.sock"
            host_ready(path, host)
            (first,) = cards_after(path, 0)
            assert first[1]["title"] == "Still open: " + again.get("events", a["id"])["subject"]
            assert first[1]["question"].endswith("Nothing runs until you ask.")
            # A Mac that reconnects after the card sees nothing new; one that starts over sees the same card once.
            assert cards_after(path, first[0]) == []
            assert run(a["id"], *rule, *person, *off)["reason"] == "duplicate"
            assert cards_after(path, first[0]) == [] and cards_after(path, 0) == [first]
        finally:
            host.terminate()
            host.wait(timeout=5)
        assert effects(Core(home / "lounge.db", backend)) == before


def closed(c, after=0):
    return [
        f["body"]["id"]
        for f in c.next_bridge(after, 100000)
        if f["type"] == "decided" and f["body"].get("id", "").startswith("suggest-")
    ]


def unrelated(c):
    raw = SCENES["promise_17"]
    _, e = c.ingest(dict(raw, payload=dict(raw["payload"], external_id="other")))
    assert notify_policy.attention(c, "other", e, RULES)["decision"] == "propose"
    return suggested(c)[-1]


@pytest.mark.parametrize("quiet,again", [("hold", "act"), ("silent", "ask")])
def test_last_correction_belongs_to_this_revision(c, quiet, again):
    from lounge import controls

    other = unrelated(c)
    a = handle(c, SCENES["promise_17"], "replay")
    verdict = c.trace(a["id"])["verdicts"][-1]["id"]
    before = effects(c)
    controls.correct(c, verdict, quiet)
    assert decide(c, a)["decision"] == "silent"
    controls.correct(c, verdict, again)
    assert decide(c, a)["decision"] == "propose"
    card = suggested(c)[-1]
    seq = c.next_bridge(0, 100000)[-1]["seq"]
    controls.correct(c, verdict, quiet)
    assert closed(c, seq) == [card["id"]]
    assert suggested(Core(c.path, c.backend)) == [other]
    assert effects(c) == before
    b = handle(c, SCENES["promise_18"], "replay")
    assert decide(c, b)["decision"] == "propose"
    controls.correct(c, verdict, quiet)
    assert len(suggested(c)) == 2 and closed(c) == [card["id"]]


def test_open_is_not_evidence_of_a_promise(c):
    for text in ("오늘 날씨 이야기", "Customer meeting"):
        _, e = c.ingest(
            dict(
                source="feed",
                kind="posting",
                subject=text,
                payload=dict(text=text, important=True),
            )
        )
        forged = dict(e, payload=SCENES["promise_17"]["payload"])
        assert (
            decide(c, forged, rules=dict(RULES, sources=["feed"]))["reason"]
            == "no_commitment"
        )
    assert not suggested(c) and effects(c) == [0, 0, 0, 0]


@pytest.mark.parametrize(
    "text",
    [
        "The promised report is not done; please finish it tomorrow",
        "It isn't finished.",
        "아직 완료되지 않았습니다",
        "미완료",
        "완료 예정입니다",
        "Done?",
        "Not yet done",
    ],
)
def test_no_positive_completion(c, text):
    raw = SCENES["promise_17"]
    _, e = c.ingest(dict(raw, payload=dict(raw["payload"], text=text)))
    assert decide(c, e)["decision"] == "propose"
    assert effects(c) == [0, 0, 0, 0]


@pytest.mark.parametrize("change", ["revision", "receipt", "correction"])
def test_an_update_just_before_the_write_lock_wins(c, monkeypatch, change):
    from lounge import controls

    a = handle(c, SCENES["promise_17"], "replay")
    writer = Core(c.path, c.backend)
    if change == "receipt":
        resolve(writer, request_of(writer, a["id"]), "approve")
    tx = c.tx
    calls = []

    def before_lock():
        monkeypatch.setattr(c, "tx", tx)
        if change == "revision":
            writer.ingest(SCENES["promise_18"])
        elif change == "receipt":
            tick(writer, stamp(seconds=11))
            assert writer.trace(a["id"])["receipts"][0]["state"] == "done"
        else:
            controls.correct(
                writer, writer.trace(a["id"])["verdicts"][-1]["id"], "hold"
            )
        calls.append(effects(writer))
        return tx()

    monkeypatch.setattr(c, "tx", before_lock)
    assert decide(c, a)["decision"] == "silent"
    assert calls == [effects(c)] and not suggested(writer)
    assert not c.q("SELECT 1 FROM store_items WHERE ns=?", notify_policy.SUGGESTIONS)


def test_forget_then_ingest_gets_a_fresh_card(c):
    from lounge import controls

    other = unrelated(c)
    _, a = c.ingest(SCENES["promise_17"])
    assert decide(c, a)["decision"] == "propose"
    first = suggested(c)[-1]
    controls.forget(c, a["id"])
    assert suggested(c) == [other]
    gone = [f["body"] for f in c.next_bridge(0, 100000) if f["type"] == "forgotten"]
    assert gone[0]["ids"] == [first["id"]] and not closed(c)
    assert (
        len(c.q("SELECT key FROM store_items WHERE ns=?", notify_policy.SUGGESTIONS))
        == 1
    )
    _, b = c.ingest(SCENES["promise_17"])
    assert b["id"] != a["id"] and decide(c, b)["decision"] == "propose"
    assert len(suggested(c)) == 2 and first not in suggested(c)
    assert decide(c, b)["reason"] == "duplicate"


@pytest.mark.parametrize("end", ["supersede", "cancel", "done"])
def test_end_closes_only_that_event_on_both_connections(c, end):
    other = unrelated(c)
    a = handle(c, SCENES["promise_17"], "replay")
    assert decide(c, a)["decision"] == "propose"
    card = suggested(c)[-1]
    seq = c.next_bridge(0, 100000)[-1]["seq"]
    writer = Core(c.path, c.backend)
    if end == "supersede":
        writer.ingest(SCENES["promise_18"])
    else:
        req = request_of(writer, a["id"])
        resolve(writer, req, "approve")
        assert suggested(c) == [other, card]
        if end == "cancel":
            writer.cancel(req["id"])
        else:
            tick(writer, stamp(seconds=11))
    assert closed(c, seq) == [card["id"]]
    assert suggested(Core(c.path, c.backend)) == [other]
    assert decide(c, a)["decision"] == "silent"
    assert closed(c, seq) == [card["id"]]


def test_only_changed_promise_facts_are_suggested_again(c):
    raw = SCENES["promise_17"]
    _, first = c.ingest(raw)
    assert decide(c, first)["decision"] == "propose"

    def revise(n, **changes):
        payload = dict(raw["payload"], source_version=n, **changes)
        _, amended = c.ingest(dict(raw, payload=payload))
        assert notify_policy.important(amended)  # Personal notification rule is unchanged.
        return amended

    old = raw["payload"]
    for n, changes in enumerate(
        [
            dict(read_calendar=old["read_calendar"] + "."),
            dict(read_calendar="시안 검토 · 회의실 변경", important=True),
            dict(read_mail=old["read_mail"].rstrip(".") + "!"),
        ],
        2,
    ):
        minor = revise(n, **changes)
        assert decide(c, minor)["reason"] == "minor_revision"
        assert not suggested(c)
    changed = revise(5, read_mail=SCENES["promise_18"]["payload"]["read_mail"])
    assert decide(c, changed)["decision"] == "propose"
    assert decide(c, changed)["reason"] == "duplicate"
    assert decide(c, first)["decision"] == "silent"
    assert len(suggested(c)) == 1 and effects(c) == [0, 0, 0, 0]


def test_explicit_due_date_is_a_material_correction(c):
    raw = SCENES["promise_17"]
    for version in (1, 2):
        p = dict(raw["payload"], source_version=version, due_at=f"2030-01-0{version}T12:00:00Z")
        _, event = c.ingest(dict(raw, payload=p))
        assert decide(c, event)["decision"] == "propose"
        assert len(suggested(c)) == 1 and effects(c) == [0, 0, 0, 0]


@pytest.mark.parametrize(
    "text, expected",
    [
        ("The promised report is done.", "done"),
        ("The promised report is not done.", "unresolved"),
        ("The promised report will be done.", "unresolved"),
        ("The promised report is done?", "unresolved"),
        ("고객 전달 완료했습니다.", "done"),
        ("고객 전달 완료하지 않았습니다.", "unresolved"),
        ("고객 전달 완료 예정입니다.", "unresolved"),
        ("고객 전달 완료했습니다?", "unresolved"),
        ("감사 보고서를 고객에게 전달해 주세요.", "unresolved"),
        ("감사합니다. 보고서도 보내 주세요.", "unresolved"),
        ("Thanks, please send the report.", "unresolved"),
        ("감사합니다.", "thanks"),
        ("감사합니다. 고맙습니다!", "thanks"),
        ("안녕하세요. 감사합니다!", "thanks"),
        ("Thanks! Thank you.", "thanks"),
        ("Thanks! Can you send it?", "unresolved"),
        ("감사합니다. 감사 보고서를 고객에게 전달해 주세요.", "unresolved"),
        ("고맙습니다!", "thanks"),
        ("Thank you so much!", "thanks"),
    ],
)
def test_saved_statement_distinguishes_completion_and_thanks(c, text, expected):
    raw = SCENES["promise_17"]
    _, event = c.ingest(dict(raw, payload=dict(raw["payload"], text=text)))
    assert c.get("events", event["id"])["payload"]["text"] == text
    result = notify_policy.suggest(
        c, event["id"], person=PERSON, rules=RULES, focused=False
    )
    assert result["reason"] == expected
    opened = expected == "unresolved"
    assert result["decision"] == ("propose" if opened else "silent")
    assert len(suggested(c)) == int(opened)
    assert effects(c) == [0, 0, 0, 0]


@pytest.mark.parametrize("field", ["subject", "text", "read_calendar"])
def test_deadline_in_a_separate_field_replaces_the_card(c, field):
    raw = SCENES["promise_17"]
    for version, day in enumerate((17, 18), start=1):
        payload = dict(raw["payload"], source_version=version, read_mail="고객에게 PDF를 전달합니다.")
        amended = dict(raw, payload=payload)
        source = amended if field == "subject" else payload
        source[field] = f"마감은 12월 {day}일입니다."
        _, event = c.ingest(amended)
        assert decide(c, event)["decision"] == "propose"
        assert decide(c, event)["reason"] == "duplicate"
        assert len(suggested(c)) == 1
        if version == 1:
            first = suggested(c)[0]["id"]
    assert closed(c) == [first] and suggested(c)[0]["id"] != first
    assert effects(c) == [0, 0, 0, 0]
