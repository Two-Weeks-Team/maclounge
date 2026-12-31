"""C5 persisted contributions, measured observation, one following offer."""

from dataclasses import replace
from datetime import datetime, timezone
from uuid import UUID
import json

import pytest

from lounge import cache_assignment as assignment, cache_contribution as cc
from lounge import cache_metrics as metrics
from lounge.cache_move_bridge import move_grant
from lounge.cache_observer import FIELDS, read_back
from lounge.cache_trial import WEEK
from test_cache_contribution import T, submit, closing
from test_cache_move_bridge import Observer
from test_cache_metric_receipts import sample
from test_cache_metrics import inputs, query, save
import test_cache_trial_host as c7_cases

book = c7_cases.book
S = metrics.Scope("M", "P", "phone-alias", "sharing", 9)
START = T // 1000 - 5


def make(book, monkeypatch, *, empty=False, backfill=False, moved=True, offset=0):
    def clock(ms):
        t = datetime.fromtimestamp(ms / 1000, timezone.utc).isoformat(
            timespec="milliseconds"
        )
        monkeypatch.setattr("cottage.core.stamp", lambda *a, **kw: t)

    def plan(key, seq):
        event = book.ingest(dict(source="paste", kind="user_share", subject=key))[1][
            "id"
        ]
        return dict(
            event=event,
            registration="P",
            mac="M",
            volume="V",
            task=key,
            revision=2,
            target="X",
            fingerprint="F",
            basis="B",
            seq=seq,
        )

    def close(p, id, ms):
        selection = str(id.int) * 64
        g = dict(
            closing(p),
            execution="U" + p["task"],
            phoneRow=dict(offer=str(id), index=0, selection=selection),
        )
        clock(ms)
        ack = cc.close_plan(book, current=lambda: g, now=lambda: ms)
        assert ack
        return dict(
            closeID=ack.upper(), offer=str(id).upper(), index=0, selection=selection
        )

    def c4(pin, seq, seconds):
        r = sample("move")
        r["sample"]["offer"] = pin["offer"]
        r["proposed"].update(seq=seq, at=seconds)
        r["moved"].update(seq=seq + 1, at=seconds + 2)
        return r

    clock(T - 1000)
    a = plan("A", 40)
    assert submit(book, a) and submit(book, a, True, at=T + 1)
    first = close(a, UUID(int=1), T + 2)
    h = dict(
        plan=a,
        approved=True,
        canRead=True,
        offer=first["offer"].lower(),
        index=0,
        execution="UA",
        session="se",
        actor="E",
        source="S",
        destination="D",
        finishedAt=T + 1000,
        seq=41,
        through=41,
        observer="O",
        row=dict(first, movedBytes=800, beforeBytes=91, afterBytes=99),
    )
    g = move_grant(book, current=lambda: h)
    assert g
    proof = cc.record_move(book, current=lambda: g)
    assert proof
    r = g["receipt"]
    clock(T + 1010)
    measurement = read_back(
        book,
        dict(ref={k: r[k] for k in (*FIELDS, "revision")}, seq=42, lookup=r["receipt"]),
        current=lambda: dict(g, evidence=proof),
        observer=Observer(107),
        now=lambda: T + 1005,
    )
    assert measurement and measurement["detail"]["freeBytes"] == 107
    clock(T + 2000)
    b = plan("B", 43)
    roles = dict(owner=["A1"], advisor=["J1"])
    ids = () if empty else ("A1", "J1")

    def current():
        history = cc.history(book, current=lambda: dict(g, reuse=list(ids)))
        return dict(
            **{k: b[k] for k in ("event", "registration", "mac", "task", "revision")},
            kind="cache-review",
            at=T + 2000 + offset,
            roles=roles,
            denied=[],
            history=history,
        )

    if backfill:
        second = close(b, UUID(int=2), T + 2100)
    clock(T + 2010)
    signal = assignment.propose(book, current=current)
    assert signal and signal["detail"]["proposalsUsingExperience"] == int(not empty)
    if not backfill and moved:
        second = close(b, UUID(int=2), T + 2100)
    h["through"] = 44 if moved else 41
    references = tuple(
        dict(
            author=item["body"]["author"],
            ml_evidence_id=item["contribution"],
            role={"owner": "researcher", "advisor": "reviewer"}[item["body"]["role"]],
            event=a["event"],
        )
        for item in current()["history"].values()
    )
    following = second["offer"] if moved else None
    if not moved:
        b = {k: b[k] for k in ("event", "registration", "mac", "task", "revision")}
    citation = metrics.Citation(following, signal["id"], b, roles, [], h, references)
    rows = [c4(first, 40, T // 1000 - 1)]
    if moved:
        rows.append(c4(second, 43, T // 1000 + 2))
    grant, src = inputs(*rows, scope=S, through=h["through"], citations=(citation,))
    src.batch["plans"] = [first, second] if moved else [first]
    pin = metrics.Assignment(signal["id"], b["event"], T + 2000 + offset, following)
    return replace(grant, assignments=(pin,)), src


def count(book, grant, src, *, start=START, **kw):
    return query(book, grant, src, scope=S, start=start, as_of=start + WEEK, **kw)


def test_actual_assignment_counts_one_doubly_cited_moved_proposal(book, monkeypatch):
    grant, src = make(book, monkeypatch)
    first = count(book, grant, src)
    assert first["earned"] == {"citingProposals": 1}
    assert first["observed"] == {
        "moves": 2,
        "movedBytes": 1600,
        "unknown24h": 2,
        "checkedProposals": 1,
    }
    assert "spent" not in first and "107" not in json.dumps(first)
    save("citations", first)
    again = replace(src, citations=src.citations * 2)
    assert count(book, grant, again) == first
    # The following offer was proposed two seconds before movement, outside the shifted period.
    shifted = count(book, grant, src, start=T // 1000 + 3)
    assert shifted["observed"]["moves"] == 1 and "earned" not in shifted
    assert "checkedProposals" not in shifted["observed"]


def test_empty_authorized_history_and_no_selection_are_different(book, monkeypatch):
    grant, src = make(book, monkeypatch, empty=True)
    r = count(book, grant, src)
    assert (
        r["earned"] == {"citingProposals": 0} and r["observed"]["checkedProposals"] == 1
    )
    save("empty-citations", r)
    grant = replace(grant, assignments=())
    src = replace(src, citations=(), batch=dict(src.batch, plans=[]))
    assert "earned" not in count(book, grant, src)


def test_late_assignment_cannot_be_retroactively_credited(book, monkeypatch):
    assert count(book, *make(book, monkeypatch, backfill=True)) is None


@pytest.mark.parametrize(
    "mode",
    [
        "old source",
        "wrong event",
        "changed id",
        "different publication",
        "through",
        "retired role",
        "withdrawn",
        "no assignment",
        "foreign Mac",
        "foreign registration",
        "no plan",
        "other close",
        "moved only",
        "another offer",
        "lost reading",
        "stale time",
        "false citation",
    ],
)
def test_c5_must_match_current_c4_and_independent_evidence(book, monkeypatch, mode):
    grant, src = make(book, monkeypatch)
    (c,) = src.citations
    if mode == "old source":
        c.prior["approved"] = False
    elif mode == "wrong event":
        c.references[0]["event"] = c.plan["event"]
    elif mode == "changed id":
        c.references[0]["ml_evidence_id"] = "absent"
    elif mode == "different publication":
        c.plan["basis"] = "another"
    elif mode == "through":
        c.prior["through"] -= 1
    elif mode == "retired role":
        c.roles["owner"].clear()
    elif mode == "withdrawn":
        c = replace(c, references=())
    elif mode == "no assignment":
        src = replace(src, citations=())
        assert count(book, grant, src) is None
        return
    elif mode == "foreign Mac":
        c.plan["mac"] = "B"
    elif mode == "foreign registration":
        c.plan["registration"] = "Q"
    elif mode == "no plan":
        src.batch["plans"].pop()
    elif mode == "other close":
        src.batch["plans"][1]["closeID"] = src.batch["plans"][0]["closeID"]
    elif mode == "moved only":
        src.batch["receipts"][0]["sample"]["interrupted"] = True
    elif mode == "another offer":
        c = replace(c, offer=src.batch["plans"][0]["offer"])
    elif mode == "lost reading":
        book.q(
            "DELETE FROM signals WHERE json_extract(data,'$.kind')=?", "cache_readback"
        )
    elif mode == "stale time":
        src.batch["receipts"][1]["proposed"]["at"] += 1
    elif mode == "false citation":
        book.q(
            "UPDATE signals SET data=json_set(data,'$.detail.proposalsUsingExperience',0) WHERE id=?",
            c.signal,
        )
    assert count(book, grant, replace(src, citations=(c,))) is None


@pytest.mark.parametrize("moved", [True, False])
def test_c5_assignment_uses_its_original_millisecond_even_without_a_move(
    book, monkeypatch, moved
):
    grant, src = make(book, monkeypatch, moved=moved, offset=5)
    result = count(book, grant, src, start=T // 1000 + 2)
    assert result["earned"] == {"citingProposals": 1}
    assert result["observed"]["checkedProposals"] == 1
    if moved:
        assert result["observed"]["moves"] == 1
    else:
        assert result["observed"] == {"checkedProposals": 1}
        assert "spent" not in result
        save("c5-only", result)
    (pin,) = grant.assignments
    for stale in (
        replace(pin, event="different"),
        replace(pin, proposed_ms=T + 2000),
        replace(pin, proposed_ms=True),
        replace(pin, offer=src.batch["plans"][0]["offer"]),
    ):
        assert count(book, replace(grant, assignments=(stale,)), src) is None
    assert count(book, replace(grant, assignments=(pin, pin)), src) is None
    # A proposal recorded at +2.005 seconds cannot be credited at the end of +2.
    earlier = query(
        book, grant, src, scope=S, start=T // 1000 + 2 - WEEK, as_of=T // 1000 + 10
    )
    assert earlier is not None and "earned" not in earlier


def test_c5_no_prior_approval_does_not_invent_a_move(book, monkeypatch):
    grant, src = make(book, monkeypatch, moved=False, empty=True)
    src = replace(src, batch=None, citations=(replace(src.citations[0], prior=None),))
    grant = replace(grant, through=None, offers=())
    result = count(book, grant, src)
    assert result["earned"] == {"citingProposals": 0}
    assert result["observed"] == {"checkedProposals": 1}
    assert "spent" not in result
    assert count(book, replace(grant, assignments=()), src) is None


def test_c5_orphan_reference_and_cross_scope_are_never_counted(book, monkeypatch):
    grant, src = make(book, monkeypatch, moved=False)
    (c,) = src.citations
    for bad in (
        replace(c, prior=None),
        replace(c, plan=dict(c.plan, registration="obsolete")),
        replace(c, plan=dict(c.plan, mac="other")),
        replace(c, plan=dict(c.plan, seq=35)),
    ):
        assert count(book, grant, replace(src, citations=(bad,))) is None


def test_late_storage_is_not_visible_at_an_earlier_query(book, monkeypatch):
    grant, src = make(book, monkeypatch, moved=False, offset=5)
    now = T // 1000 + 2
    assert query(book, grant, src, scope=S, start=now - WEEK, as_of=now) is None


def test_independent_measurements_keep_separate_units(book, tmp_path, monkeypatch):
    from test_cache_metric_receipts import RIGHT
    from test_cache_metric_journal import row

    grant, src = make(book, monkeypatch, offset=5)
    old = T // 1000 - 1000
    d3 = sample("done")
    for name in ("proposed", "moved"):
        d3[name]["at"] += old
    for name in ("decidedAt", "completedAt", "measuredAt"):
        d3["empty"][name] += old
    dec = replace(
        RIGHT,
        device=S.device,
        phone=S.phone,
        decided_at=old + 120.25,
        completed_at=old + 130.5,
    )
    src.batch["receipts"].append(d3)
    p = tmp_path / "synthetic.journal"
    p.write_text(
        "".join(json.dumps(row(old + 100, size)) + "\n" for size in (100, 100, 50))
    )
    with p.open("rb") as stream:
        tag = metrics.Journal(
            S.device,
            S.registration,
            S.grant,
            "dedicated",
            True,
            True,
            metrics.journal_stamp(stream.fileno()),
        )
        grant = replace(grant, offers=grant.offers + (dec.offer,), journal=tag)
        src = replace(src, decisions=(dec,), journal_fd=stream.fileno())
        data = count(book, grant, src, start=old)
        assert data["earned"] == {"citingProposals": 1, "emptyDeltaBytes": 10}
        assert data["spent"] == {"modelRequests": 3, "modelInputBytes": 250}
        assert data["observed"] == {
            "emptyings": 1,
            "moves": 3,
            "movedBytes": 2400,
            "unknown24h": 3,
            "checkedProposals": 1,
        }
        save("separate-units", data)
        value = count(book, grant, replace(src, decisions=()), start=old)
        assert value["earned"] == {"citingProposals": 1}
        assert value["spent"] == data["spent"]
        assert "emptyings" not in value["observed"]
