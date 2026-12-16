"""R01–R09, each on a clean ledger, with a record a reviewer can check against the ledger itself.

These are authored replays on a synthetic clock. No model, account or real send is involved, and the
records say so: the model field names the replay and the transcript file it came from.
"""

import json
from pathlib import Path

from cottage.core import Core, canonical, require, sha, stamp, uid

from . import trajectory
from .executor import local_files, tick
from .graph.improve import improve
from .paths import ROOT
from .runner import handle, resolve, seed

FIXTURE = json.loads((ROOT / "fixtures/scenes.json").read_text())
SCENES = FIXTURE["scenes"]
CASSETTE = ROOT / "fixtures/cassette.jsonl"


def ledger(home, profile=None, backend=None):
    home.mkdir(parents=True)
    if profile:
        (home / "AGENTS.md").write_text(profile)
    c = Core(home / "lounge.db", *([backend] if backend else []))
    seed(c)
    return c


def run(c, name, **changes):
    event = dict(SCENES[name], **changes)
    return c.trace(handle(c, event, "replay")["id"])


def renamed(name, key):
    e = SCENES[name]
    return dict(
        e, subject=e["subject"] + " " + key, payload=dict(e["payload"], external_id=key)
    )


def outbox(c):
    folder = c.home / "outbox"
    return sorted(folder.glob("[!.]*")) if folder.exists() else []


def later(c, seconds=11):
    return tick(c, stamp(seconds=seconds), execute=local_files)


def around(c, receipt, seconds):
    """A tick at a time set by the receipt's own undo deadline, so a slow machine cannot move it across the boundary."""
    from datetime import datetime, timedelta

    end = datetime.fromisoformat(receipt["undo_until"].replace("Z", "+00:00"))
    return tick(c, stamp(end + timedelta(seconds=seconds)), execute=local_files)


def texts(c):
    """Decoded bodies of the published .eml and .ics files."""
    from email import message_from_bytes

    out = []
    for p in outbox(c):
        m = message_from_bytes(p.read_bytes())
        out.append(
            m.get_payload(decode=True).decode() if p.suffix == ".eml" else p.read_text()
        )
    return out


def cancel_at(c, receipt, seconds_before_end):
    """A cancel the host stored inside the undo window, read after the window closed."""
    from datetime import datetime, timedelta

    from .daemon import drain

    end = datetime.fromisoformat(receipt["undo_until"].replace("Z", "+00:00"))
    received = stamp(end - timedelta(seconds=seconds_before_end))
    frame = dict(
        v=1,
        id=uid(),
        type="cancel",
        body=dict(receipt_id=receipt["id"]),
        ts=received,
        received_at=received,
    )
    c.q("INSERT INTO inbox VALUES(?,?)", frame["id"], canonical(frame))
    drain(c)
    return received


def r01(home):
    c = ledger(home)
    t = run(c, "customer")
    (r,) = t["approval_requests"]
    receipt = resolve(c, r, "approve")
    early = around(c, receipt, -1)
    done = around(c, receipt, 1)
    return [c], dict(
        draft=[d["type"] for d in t["drafts"]] == ["email"],
        grounded=r["args"]["to"] == "client@example.invalid"
        and "12월 17일" in r["args"]["body"],
        undo_window_respected=early == [] and len(done) == 1,
        one_local_file=len(outbox(c)) == 1 and "12월 17일" in texts(c)[0],
    )


def r02(home):
    c = ledger(home)
    first = run(c, "customer")
    runs = len(c.q("SELECT 1 FROM node_runs"))
    again = run(c, "customer")
    spaced = dict(SCENES["customer"]["payload"])
    spaced["read_calendar"] = spaced["read_calendar"].replace(" · ", "  ·   ")
    third = c.trace(handle(c, dict(SCENES["customer"], payload=spaced), "replay")["id"])
    (r,) = first["approval_requests"]
    return [c], dict(
        same_event=again["event"]["id"] == first["event"]["id"] == third["event"]["id"],
        no_new_run=len(c.q("SELECT 1 FROM node_runs")) == runs,
        request_still_valid=not c.wait_decision(r["id"]),
    )


def r03(home):
    c = ledger(home)
    (old,) = run(c, "promise_17")["approval_requests"]
    new = run(c, "promise_18")
    stopped = c.wait_decision(old["id"])
    (r,) = new["approval_requests"]
    resolve(c, r, "approve")
    later(c)
    return [c], dict(
        old_request_stopped=bool(stopped) and stopped["type"] == "needs_review",
        new_request_names_18=("12월 18일" in r["args"]["body"]),
        only_new_body_ran=texts(c)
        and all("18일" in x and "17일" not in x for x in texts(c)),
    )


def r04(home):
    c = ledger(home / "reply")
    (r,) = run(c, "promise_17")["approval_requests"]
    mail = dict(
        source="mail",
        kind="mail_received",
        subject="Re: 고객 제안 회의",
        payload=dict(
            source_account="gmail:work",
            message_id="sent-1",
            calendar_uid="promise",
            occurrence="slot1",
            sent_by_owner=True,
            text="제안서 PDF 보내드렸습니다.",
        ),
    )
    reply = c.trace(handle(c, mail, "replay")["id"])
    later(c, 60)
    missing = ledger(home / "recipient")
    m = run(missing, "no_recipient")
    asked = [b for b in m["bridge"] if b["type"] == "card"]
    return [c, missing], dict(
        # The owner's own mail names the meeting but answers no message of it: the pending reply
        # closes and one question asks whether the promise is done.
        reply_closes_request=(c.wait_decision(r["id"]) or {}).get("type")
        == "needs_review",
        one_question=reply["event"]["revision"]["verdict"] in ("resolved", "ambiguous")
        and len([v for v in reply["verdicts"] if v["decision"] == "ask"]) <= 1,
        no_file_after_reply=outbox(c) == [],
        unknown_recipient_asks=not m["approval_requests"]
        and len(asked) == 1
        and asked[0]["body"]["reason"] == "recipient",
        no_file_for_unknown_recipient=outbox(missing) == [],
    )


def r05(home):
    rejected = ledger(home / "reject")
    (r,) = run(rejected, "promise_17")["approval_requests"]
    resolve(rejected, r, "reject", message="이번에는 보내지 않습니다.")
    later(rejected, 60)
    cancelled = ledger(home / "cancel")
    (r,) = run(cancelled, "promise_17")["approval_requests"]
    receipt = resolve(cancelled, r, "approve")
    at = cancel_at(cancelled, receipt, 1)
    later(cancelled, 60)
    revised = ledger(home / "revise")
    (r,) = run(revised, "promise_17")["approval_requests"]
    old = resolve(revised, r, "approve")
    run(revised, "promise_18")
    later(revised, 60)
    stopped = revised.get("receipts", old["id"])
    return [rejected, cancelled, revised], dict(
        reject_runs_nothing=outbox(rejected) == [],
        cancel_at_9s_runs_nothing=outbox(cancelled) == []
        and cancelled.get("receipts", receipt["id"])["state"] == "cancelled",
        cancel_time_kept=bool(at),
        correction_stops_approved_run=stopped["state"] == "blocked"
        and stopped["result"]["reason"] == "revised",
        no_old_body=all("17일" not in x for x in texts(revised)),
    )


def r06(home):
    plain = ledger(home / "default")
    prefer = ledger(home / "prefer", FIXTURE["prefer"])
    a = run(plain, "internal")
    b = run(prefer, "internal")
    customer = run(prefer, "customer")
    return [plain, prefer], dict(
        default_drafts_email=[d["type"] for d in a["drafts"]] == ["email"]
        and bool(a["approval_requests"]),
        preference_drafts_memo=[d["type"] for d in b["drafts"]] == ["note"]
        and not b["approval_requests"],
        customer_meeting_unchanged=customer["approval_requests"][0]["args"]["to"]
        == "client@example.invalid",
    )


def rejected_three(c):
    for i in range(3):
        (r,) = run(c, f"small_{i}")["approval_requests"]
        resolve(c, r, "reject", message="사내 회의는 메모로 충분합니다.")


def r07(home):
    c = ledger(home)
    rejected_three(c)
    p = improve(c)
    unchanged = c.active_graph("meeting")["version"] == 1
    c.decide_proposal(p["id"], "approve")
    memo = c.trace(handle(c, renamed("internal", "after-approval"), "replay")["id"])
    c.rollback("meeting", 1)
    restored = run(c, "internal")
    return [c], dict(
        proposal_compares_14_days=p["simulation"]["window_days"] == 14
        and len(p["simulation"]["changed"]) >= 1,
        nothing_changes_before_approval=unchanged,
        memo_after_approval=[d["type"] for d in memo["drafts"]] == ["note"]
        and not memo["approval_requests"],
        original_after_restore=bool(restored["approval_requests"]),
    )


def r08(home):
    c = ledger(home)
    rejected_three(c)
    unclear = run(c, "unclear")
    p = improve(c)
    c.decide_proposal(p["id"], "approve")
    kept = run(c, "internal_customer")
    memo = c.trace(handle(c, renamed("internal", "plain"), "replay")["id"])
    return [c], dict(
        preview_drops_no_promise=p["simulation"]["commitments_lost"] == [],
        unclear_is_not_silenced=unclear["event"]["id"]
        in p["simulation"]["commitments_kept"]
        and unclear["verdicts"][0]["decision"] == "ask",
        promise_keeps_follow_up=bool(kept["approval_requests"])
        and "12월 17일" in kept["approval_requests"][0]["args"]["body"],
        plain_internal_becomes_memo=not memo["approval_requests"],
    )


def r09(home):
    from .service import cycle

    c = ledger(home)
    for i in range(3):
        _, e = c.ingest(
            dict(
                source="mac_ax",
                kind="focus_summary",
                subject=f"focus {i}",
                payload={"items": [{"app": "Xcode", "seconds": 600}]},
            )
        )
        c.q("UPDATE events SET processed=1 WHERE id=?", e["id"])
    held = [
        c.ingest(dict(source="feed", kind="posting", subject=s))[1]
        for s in ("참고 자료", "주간 소식")
    ]
    for _ in range(3):
        cycle(c, "live")
    during = [
        f for f in c.next_bridge(0, 1000) if f["type"] in ("card", "approval_request")
    ]
    c.q(
        "UPDATE events SET data=json_set(data,'$.ts',?) WHERE json_extract(data,'$.kind')='focus_summary'",
        stamp(minutes=-40),
    )
    for _ in range(3):
        cycle(c, "live")
    cards = [f["body"] for f in c.next_bridge(0, 1000) if f["type"] == "card"]
    return [c], dict(
        held_with_reason=all(
            c.trace(e["id"])["verdicts"][0]["reason_code"] == "focus" for e in held
        ),
        nothing_during_focus=during == [],
        one_summary_after=len(cards) == 1
        and cards[0]["held"] == [e["id"] for e in held],
    )


SCENARIOS = dict(
    R01=r01, R02=r02, R03=r03, R04=r04, R05=r05, R06=r06, R07=r07, R08=r08, R09=r09
)


def record(c, out):
    """What a reviewer needs to recheck one ledger: every event, with hashes of what it read and wrote."""
    events = []
    for (id,) in c.q("SELECT id FROM events ORDER BY rowid"):
        t = c.trace(id)
        events.append(
            dict(
                id=id,
                subject=t["event"]["subject"],
                kind=t["event"]["kind"],
                revision=t["event"].get("revision"),
                evidence=[
                    dict(
                        id=x["id"],
                        source=x["source_ref"],
                        excerpt=x["excerpt"],
                        sha=sha(x["excerpt"]),
                    )
                    for x in t["evidence"]
                ],
                verdicts=[
                    dict(
                        id=v["id"],
                        decision=v["decision"],
                        reason=v.get("reason_code"),
                        evidence=v["evidence_ids"],
                        mode=v.get("mode"),
                    )
                    for v in t["verdicts"]
                ],
                tools=trajectory.names(t["tools"]),
                drafts=[
                    dict(type=d["type"], path=d["path"], sha=d["sha256"])
                    for d in t["drafts"]
                ],
                requests=[
                    dict(id=r["id"], tool=r["tool"], args=r["args"], digest=r["digest"])
                    for r in t["approval_requests"]
                ],
                decisions=[
                    dict(type=d["type"], at=d["at"], device=d.get("device"))
                    for d in t["approval_decisions"]
                ],
                receipts=[
                    dict(
                        id=r["id"],
                        state=r["state"],
                        undo_until=r.get("undo_until"),
                        result=r.get("result"),
                    )
                    for r in t["receipts"]
                ],
                runs=[
                    dict(node=n["node_id"], outcome=n["outcome"])
                    for n in t["node_runs"]
                ],
            )
        )
    return dict(
        ledger=str(c.home.resolve().relative_to(Path(out).resolve())),
        profile=sha((c.home / "AGENTS.md").read_text())
        if (c.home / "AGENTS.md").exists()
        else "default",
        graphs={
            v["flow_id"]: [v["version"], v["spec_hash"]]
            for v in c.data("SELECT data FROM graph_versions ORDER BY rowid")
        },
        events=events,
        files=[dict(name=p.name, sha=sha(p.read_text())) for p in outbox(c)],
    )


def reproduce(out):
    out = Path(out).resolve()
    # Never remove what is already there: a folder in use stops the run before anything is written.
    if out.exists() and (not out.is_dir() or any(out.iterdir())):
        raise FileExistsError(
            f"{out} already holds files; choose an empty or new folder"
        )
    out.mkdir(parents=True, exist_ok=True)
    model = expected_model()
    rows = []
    for name, scene in SCENARIOS.items():
        ledgers, checks = scene(out / name)
        rows.append(
            dict(
                scene=name,
                model=model,
                clock="synthetic",
                checks=checks,
                passed=all(checks.values()),
                ledgers=[record(c, out) for c in ledgers],
            )
        )
    (out / "scenes.jsonl").write_text("".join(canonical(r) + "\n" for r in rows))
    lines = ["| 사례 | 통과 | 확인 | 실행 ID |", "| --- | --- | --- | --- |"]
    for r in rows:
        ids = ", ".join(
            e["id"][-12:] for L in r["ledgers"] for e in L["events"] if e["verdicts"]
        )
        checks = " · ".join(f"{k} {'✓' if v else '✗'}" for k, v in r["checks"].items())
        lines.append(
            f"| {r['scene']} | {'예' if r['passed'] else '아니오'} | {checks} | {ids} |"
        )
    (out / "SCENES.md").write_text("\n".join(lines) + "\n")
    return rows


def inside(base, rel):
    """The path rel names under base, or None when it is absolute or leaves base (also through a link)."""
    if not isinstance(rel, str) or not rel or Path(rel).is_absolute():
        return None
    root = Path(base).resolve()
    path = (root / rel).resolve()
    return path if path != root and path.is_relative_to(root) else None


def expected_model():
    return dict(
        kind="replay", name="lounge-fixture", transcript=sha(CASSETTE.read_text())
    )


def check_claims(out):
    """Reject a record that cannot be traced back to its ledger. Returns the problems found.

    The record must hold every scene, each scene every ledger left on disk, and each ledger
    exactly what reading it again gives. Paths may not leave the output folder.
    """
    out = Path(out).resolve()
    problems = []
    source = out / "scenes.jsonl"
    try:
        rows = [json.loads(x) for x in source.read_text().splitlines() if x.strip()]
    except (OSError, ValueError):
        return [("record", "unreadable")]
    if not rows:
        return [("record", "empty")]
    names = [r.get("scene") for r in rows if isinstance(r, dict)]
    if names != list(SCENARIOS):
        problems.append(("record", "scenes"))
    for row in rows:
        if not isinstance(row, dict) or row.get("scene") not in SCENARIOS:
            continue
        name = row["scene"]
        if row.get("model") != expected_model():
            problems.append((name, "model"))
        checks = row.get("checks")
        if not checks or not all(checks.values()) or row.get("passed") is not True:
            problems.append((name, "checks"))
        scene_dir = out / name
        listed = set()
        for L in row.get("ledgers") or []:
            home = inside(out, str(L.get("ledger", "")))
            scene_root = scene_dir.resolve()
            if (
                home is not None
                and home != scene_root
                and not home.is_relative_to(scene_root)
            ):
                home = None
            if home is None or not (home / "v2" / "lounge.db").is_file():
                problems.append((name, "ledger path"))
                continue
            listed.add(home)
            problems += check_ledger(name, out, home, L)
        on_disk = {p.parent.parent.resolve() for p in scene_dir.glob("**/v2/lounge.db")}
        if not listed or on_disk != listed:
            problems.append((name, "ledgers"))
    return problems


def check_ledger(name, out, home, L):
    problems = []
    c = Core(home / "lounge.db")
    ids = [e["id"] for e in L.get("events", [])]
    if not ids or ids != [i for (i,) in c.q("SELECT id FROM events ORDER BY rowid")]:
        problems.append((name, "events"))
    for e in L.get("events", []):
        t = c.trace(e["id"])
        stored = {x["id"]: x["excerpt"] for x in t["evidence"]}
        for x in e.get("evidence", []):
            if stored.get(x["id"]) != x["excerpt"] or sha(x["excerpt"]) != x["sha"]:
                problems.append((name, "evidence " + x["id"]))
        if sorted(stored) != sorted(x["id"] for x in e.get("evidence", [])):
            problems.append((name, "evidence list " + e["id"]))
        for d in e.get("drafts", []):
            path = inside(home, d["path"].lstrip("/"))
            if path is None or not path.is_file() or sha(path.read_text()) != d["sha"]:
                problems.append((name, "draft " + d["path"]))
        runs = [dict(node=n["node_id"], outcome=n["outcome"]) for n in t["node_runs"]]
        receipts = [(r["id"], r["state"]) for r in t["receipts"]]
        if runs != e.get("runs") or receipts != [
            (r["id"], r["state"]) for r in e.get("receipts", [])
        ]:
            problems.append((name, "runs " + e["id"]))
    for f in L.get("files", []):
        path = inside(home / "outbox", f.get("name", ""))
        if path is None or not path.is_file() or sha(path.read_text()) != f["sha"]:
            problems.append((name, "file " + str(f.get("name"))))
    # Anything else the record says (verdicts, requests, decisions, file list) must match a fresh read.
    if record(c, out) != L and not problems:
        problems.append((name, "ledger " + L["ledger"]))
    return problems


def main(out):
    rows = reproduce(out)
    problems = check_claims(out)
    for r in rows:
        print(r["scene"], "passed" if r["passed"] else "FAILED", canonical(r["checks"]))
    require(not problems, canonical(problems))
    require(all(r["passed"] for r in rows), "scene failed")
