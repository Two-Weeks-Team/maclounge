"""A meeting about to start whose calendar and mail wait on permission: a checklist from the notification alone."""

import json
import re
from datetime import date, timedelta

import pytest
from cottage.core import Core, canonical, stamp
from test_connectors import mcp_server, synthetic_mcp
from test_retrieval import Scripted

MEETING = dict(
    source="calendar",
    kind="calendar.upcoming",
    subject="Demo meeting in 30 minutes · design review",
    payload=dict(
        text="Demo meeting in 30 minutes",
        source_account="gmail:work",
        external_id="m-1",
    ),
)
CHECKLIST = (
    '## From the notification\n- "Demo meeting in 30 minutes"\n\n'
    "## To confirm\n- Agenda and attendees in the calendar\n- Related email threads\n"
)


def notification(answers):
    for m in answers.results:
        hit = re.search(r"evidence_id (\w+)\.", str(m.content))
        if hit:
            return hit.group(1)
    return "none"


def offline_plan(content=CHECKLIST, cite=True, before=()):
    return [
        ["read_prior_state", {}],
        ["read_calendar", {}],
        ["read_mail", {}],
        *before,
        [
            "submit_verdict",
            lambda a: dict(
                decision="act",
                reason_code="eligible_due_soon",
                rationale="Prepare for the demo.",
                evidence_ids=[notification(a)] if cite else [],
                claims=[],
            ),
        ],
        ["write_draft", dict(kind="checklist", content=content)],
    ]


def granted_plan():
    def both(a):
        return [
            x["evidence_id"] for n in ("read_calendar", "read_mail") for x in a.json(n)
        ]

    return [
        ["read_prior_state", {}],
        ["read_calendar", {}],
        ["read_mail", {}],
        [
            "submit_verdict",
            lambda a: dict(
                decision="act",
                reason_code="eligible_due_soon",
                rationale="Checked both.",
                evidence_ids=both(a),
                claims=[],
            ),
        ],
        ["write_draft", dict(kind="brief", content="Review\nNeeds confirmation")],
    ]


@pytest.fixture
def lounge(monkeypatch, tmp_path, request):
    from lounge import agent
    from lounge.runner import seed

    looks, plans = [], []

    def model(*a):
        looks.append(1)
        return Scripted(steps=plans.pop(0) if plans else [])

    monkeypatch.setattr(agent, "live_model", model)
    c = Core(tmp_path / "db", getattr(request, "param", "ref"))
    seed(c)
    return c, looks, plans


def access(c, event):
    return [
        json.loads(b)
        for (b,) in c.q(
            "SELECT body_json FROM bridge_queue WHERE kind='access' AND event=? ORDER BY seq",
            event,
        )
    ]


@pytest.mark.parametrize("lounge", ["ref", "rust"], indirect=True)
def test_a_checklist_comes_from_the_notification_alone(monkeypatch, lounge):
    from lounge.runner import handle

    c, looks, plans = lounge
    calls = []
    plans.append(offline_plan())
    with mcp_server(monkeypatch, synthetic_mcp(calls)):
        e = handle(c, MEETING, "live")
    t = c.trace(e["id"])
    v = t["verdicts"][-1]
    assert [x["decision"] for x in t["verdicts"]] == ["act"] and calls == []
    assert v["rationale"].startswith("The calendar and email are not connected")
    sources = {x["id"]: x["source_ref"] for x in t["evidence"]}
    assert {sources[i] for i in v["evidence_ids"]} == {"notification"}
    assert [d["type"] for d in t["drafts"]] == ["checklist"]
    saved = (c.home / t["drafts"][0]["path"].lstrip("/")).read_text()
    assert "From the notification" in saved and "To confirm" in saved
    assert not t["approval_requests"] and not t["receipts"]
    notices = access(c, e["id"])
    assert len(notices) == 1 and "calendar and email" in notices[0]["message"]
    assert "gmail" not in json.dumps(notices)
    assert c.q("SELECT 1 FROM timers WHERE json_extract(data,'$.resume')='notice_only'")


@pytest.mark.parametrize(
    "plan,why",
    [
        (offline_plan(cite=False), "uncited"),
        (
            offline_plan(
                before=[["search_records", dict(kind="mail", question="demo")]]
            ),
            "searched",
        ),
        (offline_plan(content="Bring the demo laptop."), "no sections"),
        (
            offline_plan(
                content=CHECKLIST.replace(
                    "## To confirm", "- Attendees: Mina and Joon\n## To confirm"
                )
            ),
            "guessed",
        ),
    ],
)
def test_without_the_notification_or_its_sections_nothing_is_kept(
    monkeypatch, lounge, plan, why
):
    from lounge.runner import handle

    c, looks, plans = lounge
    calls = []
    plans.append(plan)
    with mcp_server(monkeypatch, synthetic_mcp(calls)):
        e = handle(c, MEETING, "live")
    t = c.trace(e["id"])
    refused = [
        x
        for x in t["tools"]
        if x.get("name") == "search_records" and x.get("phase") == "return"
    ]
    if why == "searched":
        # Refused, and the checklist still rests on the notification alone.
        assert refused and refused[0]["status"] != "success"
        assert [d["type"] for d in t["drafts"]] == ["checklist"]
    else:
        assert t["verdicts"][-1]["decision"] == "hold" and not t["drafts"]
    assert calls == [] and not t["approval_requests"] and not t["receipts"]
    assert len(access(c, e["id"])) == 1


@pytest.mark.parametrize("lounge", ["ref", "rust"], indirect=True)
def test_no_answer_asks_once_and_the_grant_resumes_the_same_work_once(
    monkeypatch, lounge, tmp_path
):
    from lounge.connections import grant_mcp
    from lounge.runner import handle
    from lounge.service import cycle

    c, looks, plans = lounge
    calls = []
    plans.extend([offline_plan(), granted_plan()])
    with mcp_server(monkeypatch, synthetic_mcp(calls)):
        e = handle(c, MEETING, "live")
        # No answer for hours: no model, no read, no second notice.
        for _ in range(3):
            c.q("UPDATE timers SET due=?", stamp(seconds=-90))
            cycle(c, "live")
        assert len(looks) == 1 and calls == [] and len(access(c, e["id"])) == 1
        # Another account's grant reads nothing for this one.
        grant_mcp(c, "gmail:home")
        cycle(c, "live")
        assert len(looks) == 1 and calls == []
        grant_mcp(c, "gmail:work")
        cycle(c, "live")
        assert len(looks) == 2 and sorted(x[0] for x in calls) == ["calendar", "mail"]
        # Nothing is done twice, before or after a restart.
        cycle(c, "live")
        c2 = Core(c.path, c.backend)
        cycle(c2, "live")
        assert len(looks) == 2 and len(calls) == 2
    t = c2.trace(e["id"])
    assert [v["decision"] for v in t["verdicts"]] == ["act", "act"]
    assert [d["type"] for d in t["drafts"]] == ["checklist", "brief"]
    assert (
        t["verdicts"][-1]["rationale"]
        == "Checked the calendar and email for this meeting."
    )
    notices = access(c2, e["id"])
    assert notices[0]["state"] == "not_connected" and notices[-1]["state"] == "ok"
    assert not c2.q(
        "SELECT 1 FROM timers WHERE json_extract(data,'$.resume')='notice_only'"
    )
    assert not t["approval_requests"] and not t["receipts"]


@pytest.mark.parametrize("case", ["revoked", "other_account"])
def test_a_withdrawn_or_other_grant_reads_nothing(monkeypatch, lounge, case):
    from lounge.connections import grant_mcp, revoke_mcp
    from lounge.runner import handle

    c, looks, plans = lounge
    calls = []
    plans.append(offline_plan())
    with mcp_server(monkeypatch, synthetic_mcp(calls)):
        grant_mcp(c, "gmail:work" if case == "revoked" else "gmail:home")
        if case == "revoked":
            revoke_mcp(c)
        e = handle(c, MEETING, "live")
    t = c.trace(e["id"])
    assert calls == [] and [d["type"] for d in t["drafts"]] == ["checklist"]
    assert [n["state"] for n in access(c, e["id"])] == [case]


@pytest.mark.parametrize("lounge", ["ref", "rust"], indirect=True)
@pytest.mark.parametrize(
    "content",
    [
        CHECKLIST.replace('minutes"', 'minutes" with Mina and Joon'),
        "Attendees: Mina and Joon\n" + CHECKLIST,
        "## From the notification\n\n## To confirm\n- Agenda\n",
        '## To confirm\n- Agenda\n## From the notification\n- "Demo meeting in 30 minutes"\n',
        CHECKLIST.replace('minutes"\n', 'minutes"\n- "Demo meeting in 30 minutes"\n'),
        CHECKLIST.replace('"Demo meeting in 30 minutes"', '"Demo meeting"'),
        '## From the notification\n- "Demo meeting in 30 minutes"\n\n## To confirm\n',
        CHECKLIST + '\n## From the notification\n- "Demo meeting in 30 minutes"\n',
        CHECKLIST + "\n## Already settled\n- The agenda is final.\n",
        CHECKLIST + "\nThe meeting will be held on the third floor.\n",
        CHECKLIST + "\n- Location confirmed: the third floor.\n",
        CHECKLIST.replace("Related email threads", "Attendees: Priya, Tomas"),
    ],
    ids=[
        "after-quote",
        "preface",
        "empty",
        "reversed",
        "repeated",
        "partial",
        "nothing-to-confirm",
        "twice",
        "third-section",
        "trailing-statement",
        "stated-in-list",
        "named-in-list",
    ],
)
def test_a_checklist_states_nothing_the_notification_did_not_say(lounge, content):
    from lounge.runner import handle

    c, looks, plans = lounge
    plans.append(offline_plan(content=content))
    e = handle(c, MEETING, "live")
    t = c.trace(e["id"])
    assert not t["drafts"] and not t["approval_requests"] and not t["receipts"]


def test_real_notice_checklists_still_pass():
    from lounge.agent import notice_checklist

    said = "30분 후 시연 회의 · meeting 9\n30분 후 시연 회의\nReceived: 2026-12-19T07:18:32.800Z"
    for text in [
        'From the notification\n- "30분 후 시연 회의 · meeting 9"\n\nTo confirm\n- Agenda\n- Attendees\n- Location',
        '## From the notification\n- "30분 후 시연 회의 · meeting 9"\n\n## To confirm\n- Agenda: confirm from the calendar or email.',
        "From the notification\n- “30분 후 시연 회의”\n\nTo confirm\n- Check the calendar and email for the agenda.",
    ]:
        wrong, saved = notice_checklist(text, said)
        assert wrong == [] and saved.startswith(
            '## From the notification\n- "30분 후 시연 회의'
        )
        assert "## To confirm\n- Agenda\n" in saved


@pytest.mark.parametrize("lounge", ["ref", "rust"], indirect=True)
@pytest.mark.parametrize("started", ["start", "all-day yesterday"])
def test_a_meeting_that_has_started_is_not_prepared_after_a_grant(
    monkeypatch, lounge, started
):
    from lounge.connections import grant_mcp
    from lounge.runner import handle
    from lounge.service import cycle

    c, looks, plans = lounge
    calls = []
    plans.extend([offline_plan(), granted_plan()])
    with mcp_server(monkeypatch, synthetic_mcp(calls)):
        e = handle(c, MEETING, "live")
        row = c.get("events", e["id"])
        if started == "start":
            row["payload"]["start"] = stamp(minutes=-5)
        else:
            row["payload"]["start"] = (date.today() - timedelta(days=1)).isoformat()
        c.q("UPDATE events SET data=? WHERE id=?", canonical(row), e["id"])
        grant_mcp(c, "gmail:work")
        cycle(c, "live")
    assert len(looks) == 1 and calls == []
    assert not c.q(
        "SELECT 1 FROM timers WHERE json_extract(data,'$.resume')='notice_only'"
    )


@pytest.mark.parametrize("lounge", ["ref", "rust"], indirect=True)
def test_the_saved_checklist_holds_only_quotes_and_subjects(lounge):
    from lounge.runner import handle

    c, looks, plans = lounge
    plans.append(
        offline_plan(
            content='From the notification\n- "Demo meeting in 30 minutes"\n\nTo confirm\n'
            "- Confirm the agenda and attendees from the calendar; those sources were unavailable.\n"
        )
    )
    e = handle(c, MEETING, "live")
    t = c.trace(e["id"])
    saved = (c.home / t["drafts"][0]["path"].lstrip("/")).read_text()
    assert saved == (
        '## From the notification\n- "Demo meeting in 30 minutes"\n\n'
        "## To confirm\n- Agenda\n- Attendees\n"
        "- Check these in the calendar and email once access is granted.\n"
    )


@pytest.mark.parametrize("lounge", ["ref", "rust"], indirect=True)
def test_a_held_meeting_is_not_prepared_once_it_has_started(monkeypatch, lounge):
    from lounge.connections import grant_mcp
    from lounge.runner import handle
    from lounge.service import cycle

    c, looks, plans = lounge
    calls = []
    # Read nothing and submit nothing: the run holds for want of a source.
    plans.extend([offline_plan()[:3], granted_plan()])
    with mcp_server(monkeypatch, synthetic_mcp(calls)):
        e = handle(c, MEETING, "live")
        assert c.trace(e["id"])["verdicts"][-1]["decision"] == "hold"
        row = c.get("events", e["id"])
        row["payload"]["start"] = stamp(minutes=-5)
        c.q("UPDATE events SET data=? WHERE id=?", canonical(row), e["id"])
        c.q("UPDATE timers SET due=?", stamp(minutes=-1))
        grant_mcp(c, "gmail:work")
        cycle(c, "live")
    assert len(looks) == 1 and calls == [] and not c.trace(e["id"])["drafts"]
    assert not c.q("SELECT 1 FROM timers WHERE event=?", e["id"])


def misquoted_verdict(a):
    said = notification(a)
    return dict(
        decision="act",
        reason_code="eligible_due_soon",
        rationale="Prepare for the demo.",
        evidence_ids=[said],
        claims=[
            dict(
                kind="other",
                value="Demo meeting in 30 minutes",
                evidence_id=said,
                quote='"subject":"Demo meeting in 30 minutes · design review"',
                polarity="positive",
            )
        ],
    )


@pytest.mark.parametrize("lounge", ["ref", "rust"], indirect=True)
def test_a_misquoted_notification_is_asked_once_to_quote_it_as_written(lounge):
    from lounge.runner import handle

    c, looks, plans = lounge
    plan = offline_plan()
    plans.append(plan[:3] + [["submit_verdict", misquoted_verdict]] + plan[3:])
    e = handle(c, MEETING, "live")
    t = c.trace(e["id"])
    assert [v["decision"] for v in t["verdicts"]] == ["act"]
    assert [d["type"] for d in t["drafts"]] == ["checklist"]
    assert t["verdicts"][-1]["rationale"].endswith(
        "Prepared from the notification only."
    )


@pytest.mark.parametrize("lounge", ["ref", "rust"], indirect=True)
def test_a_second_misquote_holds_and_says_nothing_was_prepared(lounge):
    from lounge.runner import handle

    c, looks, plans = lounge
    plans.append(
        offline_plan()[:3]
        + [["submit_verdict", misquoted_verdict], ["submit_verdict", misquoted_verdict]]
    )
    e = handle(c, MEETING, "live")
    t = c.trace(e["id"])
    v = t["verdicts"][-1]
    assert v["decision"] == "hold" and v["reason_code"] == "source_unavailable"
    assert (
        "Prepared" not in v["rationale"] and "Nothing was prepared." in v["rationale"]
    )
    assert v["rejected_claims"][0]["reason"] == "quote not in evidence"
    assert not t["drafts"] and not t["approval_requests"] and not t["receipts"]


@pytest.mark.parametrize("lounge", ["ref", "rust"], indirect=True)
@pytest.mark.parametrize("when", ["all-day today", "no start, old reminder"])
def test_a_meeting_not_known_to_have_started_still_resumes(monkeypatch, lounge, when):
    from lounge.connections import grant_mcp
    from lounge.runner import handle
    from lounge.service import cycle

    c, looks, plans = lounge
    calls = []
    plans.extend([offline_plan(), granted_plan()])
    with mcp_server(monkeypatch, synthetic_mcp(calls)):
        e = handle(c, MEETING, "live")
        row = c.get("events", e["id"])
        if when == "all-day today":
            row["payload"]["start"] = date.today().isoformat()
        else:
            # The reminder's own time says nothing about when the meeting begins.
            row["ts"] = stamp(hours=-30)
        c.q("UPDATE events SET data=? WHERE id=?", canonical(row), e["id"])
        grant_mcp(c, "gmail:work")
        cycle(c, "live")
    assert len(looks) == 2 and sorted(x[0] for x in calls) == ["calendar", "mail"]
