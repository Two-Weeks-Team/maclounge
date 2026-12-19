"""Notification plan F: which allowed model path judges an event, one promotion at most, and a hold with a manual
alternative when no path may be called. Live runs here use scripted models: nothing reaches a provider."""

import json

import pytest
from cottage.core import Core
from lounge import agent, model_route
from lounge.runner import seed
from lounge.service import cycle
from test_retrieval import Scripted, mail, submit


@pytest.fixture(params=["ref", "rust"])
def c(request, tmp_path):
    c = Core(tmp_path / "db", request.param)
    seed(c)
    return c


@pytest.fixture
def models(monkeypatch):
    """The models a run asked for, by name, each a scripted model following the same plan."""
    built, plan = [], []

    def make(name=None):
        built.append(name)
        return Scripted(steps=plan)

    monkeypatch.setattr(agent, "live_model", make)
    monkeypatch.setenv(
        "LOUNGE_MODEL_ROUTES",
        json.dumps(dict(light="apple:foundation", precise="apple:foundation")),
    )
    return built, plan


def held():
    return [
        ["read_prior_state", {}],
        ["read_source", {}],
        submit("hold", lambda a: a.source(), lambda a: []),
    ]


def unsure(a):
    return dict(
        decision="hold",
        reason_code="info_missing",
        rationale="시험",
        evidence_ids=a.source(),
        question=None,
        claims=[],
    )


def run_live(c, text, **extra):
    e = mail(c, "m1", text, **extra)
    c.q("UPDATE events SET processed=0 WHERE id=?", e["id"])
    cycle(c, "live")
    return e, c.trace(e["id"])


def routes_of(c, e):
    rows = c.q("SELECT data FROM evidence WHERE event=?", e["id"])
    return [
        json.loads(json.loads(d)["excerpt"])
        for (d,) in rows
        if json.loads(d)["source_ref"] == "model_route"
    ]


@pytest.mark.parametrize(
    "text,extra,path,why",
    [
        ("마감이 18일로 바뀌었습니다.", {}, "light", ["everyday"]),
        ("제안서 검토 부탁드립니다.", {}, "precise", ["review"]),
        (
            "일정표를 붙입니다.",
            dict(attachments=[dict(name="일정표.txt", text="18일")]),
            "precise",
            ["attachment"],
        ),
        (
            "시안입니다.",
            dict(attachments=[dict(name="시안.png", text="")]),
            "precise",
            ["attachment", "image"],
        ),
        ("자료는 https://example.invalid/a 에 있습니다.", {}, "precise", ["link"]),
    ],
)
def test_route_by_what_the_event_carries(c, text, extra, path, why):
    e = mail(c, "m1", text, **extra)
    got = model_route.choose(c, e)
    assert (got["path"], got["reasons"], got["hold"]) == (path, why, None)
    assert got["price_confirmed"] == 0.0 and got["input_bytes_estimate"] > 0


def test_route_limits_promote_once_and_record_why(c, models):
    """A light verdict that cannot decide is judged once more on the precise path; a second hold stands."""
    built, plan = models
    plan[:] = [
        ["read_prior_state", {}],
        ["read_source", {}],
        ["submit_verdict", unsure],
        ["submit_verdict", unsure],
    ]
    e, t = run_live(c, "마감이 바뀌었다고 하는데 날짜가 없습니다.")
    assert built == ["apple:foundation", "apple:foundation"]
    (v,) = t["verdicts"]
    assert (v["decision"], v["reason_code"]) == ("hold", "info_missing")
    first, second = routes_of(c, e)
    assert (
        first["path"] == "light" and second["path"] == "precise" and second["promoted"]
    )
    names = [r["name"] for r in t["tools"] if r.get("phase") == "call"]
    assert names.count("promote_route") == 1 and names.count("choose_route") == 1


@pytest.mark.parametrize(
    "env,why",
    [
        (dict(LOUNGE_MODEL_BUDGET=json.dumps(dict(calls=0))), "over budget"),
        (dict(LOUNGE_MODEL_BUDGET=json.dumps(dict(input_bytes=10))), "over budget"),
        (
            dict(
                LOUNGE_MODEL="openai:unit",
                OPENAI_API_KEY="only-for-unit-tests",
                LOUNGE_MODEL_ROUTES="{}",
            ),
            "cost unknown",
        ),
        (
            dict(LOUNGE_MODEL_ROUTES=json.dumps(dict(light="openai:other"))),
            "no allowed route",
        ),
        (dict(LOUNGE_MODEL_ROUTES="not json"), "configuration invalid"),
        (
            dict(LOUNGE_MODEL_ROUTES=json.dumps(dict(light=123))),
            "configuration invalid",
        ),
        (
            dict(LOUNGE_MODEL_ROUTES=json.dumps(dict(light="apple:missing"))),
            "configuration invalid",
        ),
        (
            dict(LOUNGE_MODEL_BUDGET=json.dumps(dict(calls="1"))),
            "configuration invalid",
        ),
        (
            dict(LOUNGE_MODEL_BUDGET=json.dumps(dict(calls=None))),
            "configuration invalid",
        ),
        (
            dict(LOUNGE_MODEL_BUDGET=json.dumps(dict(calls=1.5))),
            "configuration invalid",
        ),
        (
            dict(LOUNGE_MODEL_BUDGET=json.dumps(dict(calls=True))),
            "configuration invalid",
        ),
        (
            dict(
                LOUNGE_MODEL="openai:unit",
                OPENAI_API_KEY="only-for-unit-tests",
                LOUNGE_MODEL_ROUTES="{}",
                LOUNGE_MODEL_COSTS=json.dumps({"openai:unit": False}),
            ),
            "cost unknown",
        ),
    ],
)
def test_route_holds_with_a_manual_alternative_and_calls_nothing(
    c, models, monkeypatch, env, why
):
    built, plan = models
    for k, val in env.items():
        monkeypatch.setenv(k, val)
    plan[:] = held()
    e, t = run_live(c, "마감이 18일로 바뀌었습니다.")
    assert built == []
    (v,) = t["verdicts"]
    assert (v["decision"], v["reason_code"]) == ("hold", "model_route")
    assert v["rationale"] == model_route.MANUAL
    (r,) = routes_of(c, e)
    assert r["hold"] == why
    assert not [x for x in t["tools"] if x.get("phase") == "model"]


def test_no_promotion_past_the_budget_or_from_the_precise_path(c, models, monkeypatch):
    built, plan = models
    plan[:] = [
        ["read_prior_state", {}],
        ["read_source", {}],
        ["submit_verdict", unsure],
    ]
    # The day's calls are spent by the light run, so the precise path is held and nothing is promoted.
    monkeypatch.setenv("LOUNGE_MODEL_BUDGET", json.dumps(dict(calls=3)))
    e, t = run_live(c, "마감이 바뀌었다고 하는데 날짜가 없습니다.")
    assert built == ["apple:foundation"] and len(routes_of(c, e)) == 1
    # A precise run is never promoted again.
    monkeypatch.delenv("LOUNGE_MODEL_BUDGET")
    built.clear()
    e2 = mail(c, "m2", "제안서 검토 부탁드립니다. 날짜가 없습니다.")
    c.q("UPDATE events SET processed=0 WHERE id=?", e2["id"])
    cycle(c, "live")
    assert built == ["apple:foundation"] and [r["path"] for r in routes_of(c, e2)] == [
        "precise"
    ]


def test_the_precise_path_reads_nothing_it_was_not_granted(c, models):
    """An attachment and a link send the event to the precise path; the run still has only its own tools."""
    built, plan = models
    plan[:] = [
        ["read_prior_state", {}],
        ["read_source", {}],
        ["fetch_url", dict(url="https://example.invalid/a")],
        submit("hold", lambda a: a.source(), lambda a: []),
    ]
    e, t = run_live(
        c,
        "자료는 https://example.invalid/a 에 있습니다.",
        attachments=[dict(name="시안.png", text="")],
    )
    answers = {r["name"]: r["status"] for r in t["tools"] if r.get("phase") == "return"}
    assert answers.get("fetch_url") == "denied"
    assert routes_of(c, e)[0]["path"] == "precise"


def counted(monkeypatch):
    """Model calls as they reach the model, by the name each model was built for."""
    seen = []
    original = Scripted._generate

    def observed(self, *args, **kw):
        seen.append(1)
        return original(self, *args, **kw)

    monkeypatch.setattr(Scripted, "_generate", observed)
    return seen


@pytest.mark.parametrize("limit", [1, 2])
def test_the_days_calls_stop_right_before_the_call_that_would_pass_them(
    c, models, monkeypatch, limit
):
    """The path is open when chosen (no call spent yet), yet the run needs more calls than are left: it stops at the
    limit and is held with the manual alternative, not left to pass it."""
    built, plan = models
    seen = counted(monkeypatch)
    plan[:] = held()
    monkeypatch.setenv("LOUNGE_MODEL_BUDGET", json.dumps(dict(calls=limit)))
    e, t = run_live(c, "마감이 18일로 바뀌었습니다.")
    assert len(seen) == limit == model_route.spent_today(c)["calls"]
    (v,) = t["verdicts"]
    assert (v["decision"], v["reason_code"], v["rationale"]) == (
        "hold",
        "model_route",
        model_route.MANUAL,
    )
    denied = [
        r for r in t["tools"] if r.get("phase") == "model" and r["status"] == "denied"
    ]
    assert len(denied) == 1


def test_the_days_input_bytes_count_what_each_call_sends(c, models, monkeypatch):
    built, plan = models
    seen = counted(monkeypatch)
    plan[:] = held()
    # The choice's estimate fits, but the calls together would send more: the run stops before passing it.
    monkeypatch.setenv("LOUNGE_MODEL_BUDGET", json.dumps(dict(input_bytes=100)))
    e, t = run_live(c, "마감이 18일로 바뀌었습니다.")
    assert seen and model_route.spent_today(c)["input_bytes"] <= 100
    assert t["verdicts"][0]["reason_code"] == "model_route"


def test_the_days_calls_count_every_run(c, models, monkeypatch):
    built, plan = models
    seen = counted(monkeypatch)
    plan[:] = held()
    monkeypatch.setenv("LOUNGE_MODEL_BUDGET", json.dumps(dict(calls=5)))
    used = []
    for n in (1, 2):
        e = mail(c, f"m{n}", f"마감이 1{n}일로 바뀌었습니다.", thread=f"t-{n}")
        c.q("UPDATE events SET processed=0 WHERE id=?", e["id"])
        cycle(c, "live")
        used.append(len(seen))
    # The first run takes four calls; the second has one left and stops there.
    assert used == [4, 5] and model_route.spent_today(c)["calls"] == 5


@pytest.mark.parametrize(
    "body", ["제안서 검토 부탁드립니다.", "자료는 https://example.invalid/a 입니다."]
)
def test_a_review_or_link_in_the_body_takes_the_precise_path(c, body):
    e = mail(c, "m1", "", body=body)
    assert model_route.choose(c, e)["path"] == "precise"


def test_openai_retry_requires_a_verdict_tool_until_accepted(c):
    from types import SimpleNamespace
    from langchain_core.messages import AIMessage

    e = mail(c, "missing", "기한을 다시 알려주세요.")
    g = agent.Guard(c, e["id"], "run", "node", ["submit_verdict"],
                    route={"model": "openai:test"})
    req = SimpleNamespace(messages=[], tool_choice=None)
    req.override = lambda **kw: SimpleNamespace(**{**vars(req), **kw})
    choices = []

    def answer(request):
        choices.append(request.tool_choice)
        return AIMessage(content="")

    g.wrap_model_call(req, answer)
    assert choices == ["required"]


@pytest.mark.parametrize(
    "allowed, read, last, choice",
    [
        # Both meeting sources read and the verdict sent back for its citations: resubmit it next.
        ({"read_calendar", "read_mail"}, ("read_calendar", "read_mail"), "error", "submit_verdict"),
        # One side unread: the model may still read; nothing is forced.
        ({"read_calendar", "read_mail"}, ("read_calendar",), "error", "required"),
        # No verdict sent back yet: no change from before.
        ({"read_calendar", "read_mail"}, ("read_calendar", "read_mail"), None, "required"),
        # Not a meeting: other flows keep their choice.
        ({"read_source"}, ("read_source",), "error", "required"),
    ],
    ids=["meeting-sent-back", "one-side-unread", "no-verdict-yet", "not-a-meeting"],
)
def test_a_meeting_verdict_sent_back_is_resubmitted_next(c, allowed, read, last, choice):
    """granted-J sealed-meeting-21: after both reads, a verdict citing one source was sent back, and the model
    reread refused sources five times until the run was held without a verdict."""
    from types import SimpleNamespace
    from langchain_core.messages import AIMessage
    from lounge import trajectory

    e = mail(c, "meeting", "회의 준비")
    g = agent.Guard(
        c, e["id"], "run", "node", ["submit_verdict", "write_draft", *allowed],
        acted=lambda: False, route={"model": "openai:test"},
    )
    for name in read:
        trajectory.call(c, e["id"], "run", "node", name, name, {})
        trajectory.answer(c, e["id"], "run", "node", name, name, "success")
    if last:
        trajectory.call(c, e["id"], "run", "node", "v", "submit_verdict", {})
        trajectory.answer(c, e["id"], "run", "node", "v", "submit_verdict", last)
    req = SimpleNamespace(messages=[], tool_choice=None)
    req.override = lambda **kw: SimpleNamespace(**{**vars(req), **kw})
    seen = []

    def answer(request):
        seen.append(request)
        return AIMessage(content="")

    g.wrap_model_call(req, answer)
    assert [r.tool_choice for r in seen] == [choice]
    # The model is not told an earlier proposal awaits review: that note is for a promoted run only.
    assert seen[0].messages == []


def test_live_act_must_prepare_a_draft_before_finishing(c):
    from types import SimpleNamespace
    from langchain_core.messages import AIMessage
    from lounge import trajectory

    e = mail(c, "draft", "자료를 정리해주세요.")
    g = agent.Guard(
        c, e["id"], "run", "node", ["submit_verdict", "write_draft"],
        acted=lambda: True, route={"model": "openai:test"},
    )
    req = SimpleNamespace(messages=[], tool_choice=None)
    req.override = lambda **kw: SimpleNamespace(**{**vars(req), **kw})
    choices = []

    def answer(request):
        choices.append(request.tool_choice)
        return AIMessage(content="")

    for name in ("submit_verdict", "write_draft"):
        trajectory.call(c, e["id"], "run", "node", name, name, {})
        trajectory.answer(c, e["id"], "run", "node", name, name, "success")
        g.wrap_model_call(req, answer)
    # Only the private draft may be written. Once saved, do not pay for a closing message.
    assert choices == ["write_draft"]


@pytest.mark.parametrize("source,kind", [("feed", "posting"), ("paste", "user_share")])
def test_public_context_before_first_paid_call(c, models, monkeypatch, source, kind):
    from lounge.runner import handle

    monkeypatch.setenv("OPENAI_API_KEY", "only-for-unit-tests")
    monkeypatch.setenv("LOUNGE_MODEL", "openai:unit")
    monkeypatch.setenv("LOUNGE_MODEL_ROUTES", "{}")
    monkeypatch.setenv("LOUNGE_MODEL_COSTS", '{"openai:unit":0.01}')
    built, plan = models
    public = source == "feed"
    plan.extend([["read_prior_state", {}], ["read_source", {}]])
    if public:
        plan.append(["read_file", {"file_path": "/skills/reading-triage/SKILL.md"}])
    plan.append(
        [
            "submit_verdict",
            lambda a: dict(
                decision="silent",
                reason_code="ineligible",
                rationale="Unrelated.",
                evidence_ids=a.source(),
                claims=[],
            ),
        ]
    )
    e = handle(
        c,
        dict(
            source=source,
            kind=kind,
            subject="Review",
            payload={"text": "Unrelated meeting."},
        ),
        "live",
    )
    t = c.trace(e["id"])
    assert built == ["openai:unit"]
    calls = [r for r in t["tools"] if r["phase"] == "call"][1:]
    assert [r["name"] for r in calls] == [s[0] for s in plan]
    paid = [r for r in t["tools"] if r["phase"] == "model"]
    assert len(paid) == (1 if public else 3)
    assert calls[-1]["role"] == "assistant"
    if public:
        assert all(r["role"] == "system" for r in calls[:-1])
        assert paid[0]["seq"] > calls[2]["seq"]
        assert paid[0]["input_bytes"] == paid[0]["context_bytes"] > 100
    assert t["verdicts"][0]["decision"] == "silent"
    assert not t["drafts"] and not t["approval_requests"] and not t["receipts"]


def test_public_checklist_is_complete_without_an_external_proposal(
    c, models, monkeypatch
):
    from lounge.runner import handle

    monkeypatch.setenv("OPENAI_API_KEY", "only-for-unit-tests")
    monkeypatch.setenv("LOUNGE_MODEL", "openai:unit")
    monkeypatch.setenv("LOUNGE_MODEL_ROUTES", "{}")
    monkeypatch.setenv("LOUNGE_MODEL_COSTS", '{"openai:unit":0.01}')
    _, plan = models
    plan.extend(
        [
            ["read_prior_state", {}],
            ["read_source", {}],
            ["read_file", {"file_path": "/skills/reading-triage/SKILL.md"}],
            submit("act", lambda a: a.source(), lambda a: []),
            [
                "write_draft",
                dict(kind="checklist", content="Review scope and materials."),
            ],
        ]
    )
    event = handle(
        c,
        dict(
            source="feed",
            kind="posting",
            subject="Review",
            payload={"text": "Please review the materials."},
        ),
        "live",
    )
    t = c.trace(event["id"])
    assert t["verdicts"][0]["decision"] == "act"
    assert len(t["drafts"]) == 1 and not t["approval_requests"] and not t["receipts"]
    assert sum(r["phase"] == "model" for r in t["tools"]) == 2
