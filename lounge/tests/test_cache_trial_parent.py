"""Synthetic, in-process host. The test child never runs a binary or touches a device."""

from copy import deepcopy
from dataclasses import asdict, replace
from datetime import datetime, timezone
from hashlib import sha256
import json
from pathlib import Path
import subprocess

import pytest

from cottage.core import Core, canonical
from lounge import cache_host, cache_trial_parent as parent, team_bridge
from lounge.cache_trial import Trial
from lounge.cache_trial_host import Access, Scope

START = 1924992000
SCOPE = Scope(
    "mac", "registration", "share", 7, "experiment", "earlier", "alice", "bob"
)


def header(actor, role):
    return dict(
        machine="mac",
        device_id="mac",
        physical_id="machine",
        actor_id=actor,
        appointment_id=f"job-{role}",
        role_id=role,
        paired=True,
        session_id=f"private-{role}",
        valid_until=200,
        protocol="team.parent.v1",
    )


def originals(agree=True):
    def member(role, epoch):
        return dict(
            appointment=dict(appointment_id=f"job-{role}", epoch=epoch),
            read_grant=f"private-read-{role}",
        )

    context = dict(
        scope=asdict(SCOPE),
        current_revision=1,
        publication=5,
        window={"from": 40, "until": 100},
        project=dict(
            project_id="project",
            room_id="room",
            wiki=dict(
                owner="publisher",
                document="document",
                case_id="example",
                purpose="plan",
            ),
        ),
        proposer=member("researcher", 3),
        reviewer=member("reviewer", 4),
    )
    body = dict(
        kind="c7.cache-observation.v1",
        case_id="example",
        rule="cache.min_idle_days",
        device="mac",
        physical_id="machine",
        registration="registration",
        grant="share",
        selection=7,
        reference="earlier",
        receipt="previous",
        sequence=30,
        moved_at=6,
        observed_at=27,
        regenerated=False,
    )

    def claim(action, actor, role, seq, elapsed, utc, value, retain):
        auth = header(actor, role)
        stamp = datetime.fromtimestamp(utc, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        private = dict(
            source=f"original-{seq}",
            session_id=auth["session_id"],
            revision=2,
            sequence=seq,
            measured_at=stamp,
            observed_at=elapsed,
            value=value,
            retain_until=retain,
        )
        frame = dict(
            session_id=auth["session_id"],
            sequence=1,
            now=elapsed,
            expected=dict(protocol="cottage.rule-trial-evidence.v1", action=action),
            context=deepcopy(context),
            statement=private,
        )
        return parent.Submission(auth, frame, utc)

    p = claim(
        "propose",
        "alice",
        "researcher",
        34,
        54,
        START + 9,
        {"cache.min_idle_days": 3},
        70,
    )
    r = claim("review", "bob", "reviewer", 39, 58, START + 10, agree, 77)
    window = {"from": 2, "until": 102}
    registration = dict(
        id="registration",
        owner="owner",
        device="mac",
        physical_id="machine",
        generation=2,
        window=dict(window),
    )
    consent = dict(
        registration_id="registration",
        registration_generation=2,
        generation=8,
        window=dict(window),
    )
    roster = dict(
        status="ok",
        device_id="mac",
        case_id="example",
        members=[
            dict(
                actor=context["scope"][name],
                role=role,
                appointment=deepcopy(context[name]["appointment"]),
                window=dict(window),
            )
            for name, role in (("proposer", "researcher"), ("reviewer", "reviewer"))
        ],
        publication=dict(
            evidence_id=5,
            version=dict(
                revision=3, digest=list(sha256(canonical(body).encode()).digest())
            ),
        ),
    )
    return parent.Origin(registration, consent, roster, context, body, 33, p, r)


def answer(o):
    def statement(c, value):
        return dict(
            scope=deepcopy(o.context["scope"]),
            actor=c.header["actor_id"],
            source=c.frame["statement"]["source"],
            revision=2,
            value=value,
        )

    def proof(c):
        return {
            k: c.frame["statement"][k]
            for k in ("measured_at", "sequence", "observed_at", "retain_until")
        }

    return dict(
        status="ok",
        proposal=statement(o.proposal, '{"cache.min_idle_days":3}'),
        review=statement(o.review, o.review.frame["statement"]["value"]),
        provenance=dict(
            publication=o.context["publication"],
            observation=o.body["reference"],
            regenerated=o.body["regenerated"],
            proposal=proof(o.proposal),
            review=proof(o.review),
        ),
    )


class Service:
    def __init__(self, tmp_path, backend="ref"):
        self.backend = backend
        self.root = tmp_path
        self.binary = tmp_path / "bridge"
        self.binary.write_bytes(b"synthetic-test-double")
        self.digest = sha256(self.binary.read_bytes()).hexdigest()
        self.origin = originals()
        self.ticket = "ticket-a"
        self.header = header("owner", "owner")
        self.depth = 0
        self.sent = []
        self.lookups = []
        self.next_live = lambda action, live: live
        self.on_send = lambda: answer(self.origin)
        self.reopen()

    def reopen(self):
        if hasattr(self, "book") and self.backend == "ref":
            self.book.db.close()
        self.book = Core(self.root / "state.db", self.backend)
        cache_host.connect(self.book, lambda host: self.result.append(self.task(host)))
        self.host = cache_host.CacheHost.start(self.book)

    def __enter__(self):
        assert self.depth == 0
        self.depth = 1

    def __exit__(self, *args):
        self.depth = 0

    def current(self, action):
        assert self.depth == 1
        self.lookups.append((action, self.book.depth))
        actor = {"inspect": None, "propose": "alice", "review": "bob"}[action]
        return self.next_live(
            action,
            parent.Current(
                deepcopy(self.origin),
                Access(SCOPE, 1, True, actor),
                deepcopy(self.header),
                self.ticket,
                60,
                START + 13,
                START + 15,
            ),
        )

    def exchange(self, program, folder, control, request):
        assert not self.depth and not self.book.depth
        assert (
            Path(program) != self.binary
            and Path(program).read_bytes() == self.binary.read_bytes()
        )
        assert Path(folder) == self.root
        cmd = dict(action="inspect", protocol="cottage.rule-trial-evidence.v1")
        assert json.loads(request) == cmd
        auth, frame = map(json.loads, control.splitlines())
        assert auth == self.header and frame == dict(
            session_id=auth["session_id"],
            sequence=1,
            now=60,
            expected=cmd,
            context=self.origin.context,
            statement=None,
        )
        self.sent.append(cmd["action"])
        return self.on_send()

    def read(self):
        return Trial(self.book, SCOPE.device).read()

    def transfer(self, host, **kwargs):
        args = dict(
            origin=self.origin,
            request=self.ticket,
            current=self.current,
            guard=self,
            program=self.binary,
            sha256=self.digest,
            workspace=self.root,
        )
        return parent.receive(host, **(args | kwargs))

    def run(self, **kwargs):
        original_depth = self.book.depth
        self.result = []
        self.task = lambda host: self.transfer(host, **kwargs)
        self.host.poll()
        (received,) = self.result
        assert self.book.depth == original_depth and self.depth == 0
        return received


@pytest.fixture
def service(tmp_path, monkeypatch):
    p = Service(tmp_path)
    monkeypatch.setattr(team_bridge, "exchange", p.exchange)
    yield p
    p.book.db.close()


@pytest.mark.parametrize("agree", [True, False])
def test_live_originals_and_reopen_have_two_events_and_no_trial(service, agree):
    s = service
    s.origin = originals(agree)
    assert s.run() == parent.Result(2, agree)
    state = s.read()
    assert state["events"] == [
        dict(seq=1, at=START + 9, action="propose"),
        dict(seq=2, at=START + 10, action="agree" if agree else "oppose"),
    ]
    assert state["review"]["agree"] is agree
    assert state["review"]["agent"] == "bob"
    assert state["proposer"] == "alice"
    assert state["authority"]["scope"] == asdict(SCOPE)
    assert all(key not in state for key in ("preview", "start", "end", "verdict"))
    for private in (
        "private-",
        "ticket-a",
        "measured_at",
        "session_id",
        "previous",
        "machine",
    ):
        assert private not in json.dumps(state)
    assert {"propose", "review"} == {action for action, depth in s.lookups if depth}
    assert s.sent == ["inspect", "inspect"]
    s.reopen()
    before = s.book.db.total_changes
    assert s.run() == parent.Result(0, agree)
    assert s.read() == state and s.book.db.total_changes == before
    assert len(s.book.q("SELECT * FROM store_items")) == 1


def test_unavailable_owner_and_missing_role_never_become_opposition(service):
    s = service
    assert s.transfer(s.host) is None
    assert s.run(current=lambda _: None) is None
    assert s.run(origin=None) is None
    assert s.run(origin=replace(s.origin, review=None)) is None
    assert s.run(request="old") is None
    assert s.run(sha256="0" * 64) is None
    assert not s.sent
    s.on_send = lambda: {"status": "unavailable"}
    assert s.run() is None and s.read() is None


def test_proposal_only_reopens_but_must_match_original_pair(service):
    s = service
    s.next_live = lambda action, live: (
        None if action == "review" and s.book.depth else live
    )
    assert s.run() is None
    partial = s.read()
    assert partial["events"] == [dict(seq=1, at=START + 9, action="propose")]
    assert "review" not in partial
    s.reopen()
    s.next_live = lambda action, live: live
    saved = s.origin
    other = deepcopy(saved)
    other.roster["publication"]["version"]["revision"] += 1
    for altered in (
        replace(saved, consent=dict(saved.consent, generation=9)),
        replace(
            saved,
            registration=dict(saved.registration, generation=3),
            consent=dict(saved.consent, registration_generation=3),
        ),
        replace(saved, body=dict(saved.body, receipt="other")),
        other,
        originals(False),
    ):
        s.origin = altered
        assert s.run() is None and s.read() == partial
    s.origin = saved
    assert s.run() == parent.Result(1, True)
    assert len(s.read()["events"]) == 2


def test_interrupted_response_does_not_commit(service):
    s = service

    def blocked():
        raise subprocess.TimeoutExpired("synthetic", 5)

    s.on_send = blocked
    assert s.run() is None and not s.read()


@pytest.mark.parametrize(
    "case",
    [
        "registration",
        "other device",
        "renewal",
        "consent",
        "appointment",
        "membership",
        "appointment ends",
        "publication",
        "publication digest",
        "case",
        "observer",
        "held",
        "proposer reused",
    ],
)
def test_respondent_alone_never_authenticates_a_publication(service, case):
    s = service
    o = s.origin
    if case == "registration":
        o.registration["id"] = "another"
    elif case == "other device":
        o.registration["physical_id"] = "other"
    elif case == "renewal":
        o.consent["registration_generation"] += 1
    elif case == "consent":
        o.consent["window"]["until"] = 60
    elif case == "membership":
        o.roster["members"].pop()
    elif case == "appointment":
        o.roster["members"][0]["appointment"]["epoch"] += 1
    elif case == "appointment ends":
        o.roster["members"][1]["window"]["until"] = 60
    elif case == "publication":
        o.roster["publication"]["evidence_id"] += 1
    elif case == "publication digest":
        o.roster["publication"]["version"]["digest"][1] += 1
    elif case == "case":
        o.roster["case_id"] = "different"
    elif case == "observer":
        o.body["moved_at"] += 1
    elif case == "held":
        o.roster["status"] = "unavailable"
    elif case == "proposer reused":
        o.roster["members"][1]["actor"] = "alice"
    assert s.run() is None
    assert not s.sent and not s.read()


@pytest.mark.parametrize("action", ["inspect", "propose", "review"])
def test_no_child_without_all_purposes(service, action):
    s = service
    s.next_live = lambda purpose, v: (
        replace(v, access=replace(v.access, allowed=False)) if purpose == action else v
    )
    assert s.run() is None
    assert not s.sent and not s.read()


@pytest.mark.parametrize(
    "mode",
    [
        "scope",
        "timestamp",
        "elapsed",
        "sequence",
        "expiry",
        "source",
        "identity",
        "generation",
        "publication",
        "other case",
        "refusal",
        "review missing",
        "stamp extra",
        "statement type",
        "rule",
        "different receipt result",
    ],
)
def test_do_not_trust_the_first_reply_if_the_second_changes(service, mode):
    s = service

    def change():
        value = answer(s.origin)
        if len(s.sent) == 1:
            return value
        p = value["provenance"]
        if mode == "scope":
            value["review"]["scope"]["grant"] = "expired"
        elif mode == "timestamp":
            p["review"]["measured_at"] = "2031-01-01T00:00:01Z"
        elif mode == "elapsed":
            p["review"]["observed_at"] += 1
        elif mode == "sequence":
            p["proposal"]["sequence"] = 1
        elif mode == "expiry":
            p["proposal"]["retain_until"] += 1
        elif mode == "source":
            value["proposal"]["source"] = "substituted"
        elif mode == "identity":
            value["review"]["actor"] = "alice"
        elif mode == "generation":
            value["proposal"]["scope"]["selection"] += 1
        elif mode == "publication":
            p["publication"] += 1
        elif mode == "other case":
            p["observation"] = "other"
        elif mode == "refusal":
            value["review"]["value"] = False
        elif mode == "review missing":
            value.pop("review")
        elif mode == "stamp extra":
            p["review"]["approval"] = True
        elif mode == "statement type":
            value["review"]["value"] = 1
        elif mode == "rule":
            value["proposal"]["value"] = '{"delete":true}'
        elif mode == "different receipt result":
            p["regenerated"] = True
        return value

    s.on_send = change
    assert s.run() is None
    assert s.sent == ["inspect", "inspect"] and not s.read()


@pytest.mark.parametrize(
    "case",
    [
        "expired statement",
        "expired owner",
        "timeout",
        "rewound UTC",
        "rewound AC",
        "renew ticket",
        "wrong registration",
        "other actor",
        "version",
        "owner unpaired",
        "owner session",
        "new selection",
        "replaced publication",
        "late regrant",
    ],
)
def test_live_sources_are_checked_again_after_successful_responses(service, case):
    s = service

    def changed(action, v):
        if len(s.sent) < 2:
            return v
        if case == "expired statement":
            return replace(v, now=70)
        if case == "expired owner":
            return replace(v, header=dict(v.header, valid_until=60))
        if case == "timeout":
            return replace(v, utc=v.deadline)
        if case == "rewound UTC":
            return replace(v, utc=v.utc - 1)
        if case == "rewound AC":
            return replace(v, now=v.now - 1)
        if case == "renew ticket":
            return replace(v, ticket="next")
        if case == "wrong registration":
            return replace(
                v, access=replace(v.access, scope=replace(SCOPE, registration="other"))
            )
        if case == "other actor" and action == "review":
            return replace(v, access=replace(v.access, actor="alice"))
        if case == "version":
            return replace(v, access=replace(v.access, current=2))
        if case == "owner unpaired":
            return replace(v, header=dict(v.header, paired=False))
        if case == "owner session":
            return replace(v, header=dict(v.header, session_id="other"))
        if case == "new selection":
            return replace(
                v, access=replace(v.access, scope=replace(SCOPE, selection=8))
            )
        if case == "replaced publication":
            v.origin.roster["publication"]["evidence_id"] += 1
        elif case == "late regrant":
            v.origin.consent["generation"] += 1
        return v

    s.next_live = changed
    assert s.run() is None
    assert s.sent == ["inspect", "inspect"] and not s.read()


@pytest.mark.parametrize(
    "case",
    [
        "decision instead",
        "time map",
        "order",
        "trial day",
        "reused session",
        "reused grant",
        "reused source",
        "review first",
        "late submit",
        "unknown action",
        "string false",
        "same person",
        "unknown permission",
    ],
)
def test_authorized_pair_still_needs_two_valid_local_submissions(service, case):
    s = service
    o = s.origin
    f = o.review.frame
    p = o.proposal.frame["statement"]
    r = f["statement"]
    if case == "decision instead":
        o.context["project"]["wiki"]["purpose"] = "approval"
    elif case == "time map":
        s.origin = replace(o, proposal=replace(o.proposal, utc=p["observed_at"]))
    elif case == "order":
        r["sequence"] = p["sequence"]
    elif case == "trial day":
        p["value"] = {"cache.min_idle_days": 1}
    elif case == "reused session":
        o.review.header["session_id"] = f["session_id"] = r["session_id"] = p[
            "session_id"
        ]
    elif case == "reused grant":
        o.context["reviewer"]["read_grant"] = o.context["proposer"]["read_grant"]
    elif case == "reused source":
        r["source"] = p["source"]
    elif case == "review first":
        r["observed_at"] = 53
    elif case == "late submit":
        o.review.header["valid_until"] = f["now"]
    elif case == "unknown action":
        f["expected"]["action"] = "activate"
    elif case == "string false":
        r["value"] = "false"
    elif case == "same person":
        o.review.header["actor_id"] = "alice"
    elif case == "unknown permission":
        p["value"]["authorize"] = True
    assert s.run() is None
    assert not s.sent and not s.read()


def test_atomic_rollback_during_each_statement(service):
    s = service

    def change(action, v):
        if s.book.depth and s.read() is not None:
            return replace(v, access=replace(v.access, allowed=False))
        return v

    s.next_live = change
    assert s.run() is None and not s.read()

    # Later loss of the review grant rolls back just the second write.
    def loss(action, v):
        saved = s.read()
        if s.book.depth and action == "review" and saved and "review" in saved:
            return None
        return v

    s.next_live = loss
    assert s.run() is None and len(s.read()["events"]) == 1
    assert "review" not in s.read()
    s.reopen()
    s.next_live = lambda action, v: v
    assert s.run() == parent.Result(1, True)


def test_changed_binary_nested_transaction_and_old_pump_are_held(service):
    s = service
    with s.book.tx():
        assert s.run() is None
    assert not s.sent

    def changed():
        s.binary.write_bytes(b"replacement")
        return answer(s.origin)

    s.on_send = changed
    assert s.run() is None and not s.read() and len(s.sent) == 1
    s.binary.write_bytes(b"synthetic-test-double")

    def replaced():
        cache_host.CacheHost.start(s.book)
        return answer(s.origin)

    s.on_send = replaced
    assert s.run() is None and not s.read()


def test_preserve_original_device_order_even_when_times_match(service):
    s = service
    o = s.origin
    o.review.frame["statement"]["measured_at"] = o.proposal.frame["statement"][
        "measured_at"
    ]
    s.origin = replace(o, review=replace(o.review, utc=o.proposal.utc))
    assert s.run() == parent.Result(2, True)
    assert [v["at"] for v in s.read()["events"]] == [START + 9] * 2


def test_replayed_transport_sequence_cannot_replace_evidence_identity(service):
    s = service
    assert s.run() == parent.Result(2, True)
    old = s.read()
    s.reopen()
    s.origin.review.frame["sequence"] = 2
    assert s.run() == parent.Result(0, True) and s.read() == old


@pytest.mark.parametrize("count", [1, 2])
@pytest.mark.parametrize(
    "field, value",
    [
        ("sealed", True),
        ("conflict", True),
        ("members", {"unexpected": {}}),
        ("baseline", True),
        ("end", START + 100),
    ],
)
def test_only_an_exact_unmodified_prefix_can_resume(service, count, field, value):
    s = service
    if count == 1:
        s.next_live = lambda action, live: (
            None if action == "review" and s.book.depth else live
        )
        assert s.run() is None
        s.next_live = lambda action, live: live
    else:
        assert s.run() == parent.Result(2, True)
    saved = s.read()
    assert len(saved["events"]) == count
    saved[field] = value
    with s.book.tx():
        s.book.q(
            "UPDATE store_items SET data=? WHERE ns=? AND key=?",
            canonical(saved),
            "cache_survey_trial",
            SCOPE.device,
        )
    s.reopen()
    before = s.book.db.total_changes
    assert s.run() is None
    assert s.book.db.total_changes == before and s.read() == saved
