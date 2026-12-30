"""Import only the original C7 proposal and independent review on CacheHost.poll.

The paired owner supplies an immutable publication and both authenticated
submission records. A child reply, socket or sender cannot provide that proof.
current(purpose) is an in-memory reread of independently authenticated state.
It must return None if the registration, role, read grant, observation, clock
mapping or request is no longer verified. guard serializes that state with
revocation and replacement. Never hold it while launching or waiting on AC.

None means hold. One original may have committed before an interruption.
Retry only with a fresh owner ticket and the same original records.
"""

from copy import deepcopy
from dataclasses import asdict, dataclass
from datetime import datetime, timezone
from hashlib import sha256 as digest
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import get_ident

from cottage.core import canonical, sha
from . import cache_trial_host as api, team_bridge
from .cache_host import CacheHost
from .cache_parent import _hold
from .cache_trial import TeamRuleKey, Trial, require


@dataclass(frozen=True, repr=False)
class Submission:
    header: dict  # original authenticated author, appointment and session
    frame: dict  # original private submission, never forwarded to inspect
    utc: int  # independently matched whole UTC second for the ML clock


@dataclass(frozen=True, repr=False)
class Origin:
    registration: dict
    consent: dict
    roster: dict  # independently authorized appointments and publication version
    context: dict  # exact enrolled AC case, scope, publication and appointments
    body: dict  # original published observation, bound to the approved receipt
    shared_at: int
    proposal: Submission
    review: Submission


@dataclass(frozen=True, repr=False)
class Current:
    origin: Origin
    access: api.Access  # purpose-specific, owner inspector has actor=None
    header: dict  # currently paired owner
    ticket: str  # outstanding local request, replaced on cancellation
    now: int  # AC ledger clock
    utc: int  # independently read UTC second
    deadline: int  # exclusive UTC deadline for the outstanding request


@dataclass(frozen=True)
class Result:
    added: int
    agreed: bool


_PROTOCOL = "cottage.rule-trial-evidence.v1"
_INSPECT = dict(protocol=_PROTOCOL, action="inspect")


def _number(n):
    return type(n) is int and 0 <= n < 2**63 - 1


def _header(h, o, actor, role):
    require(
        set(h)
        == {
            "protocol",
            "machine",
            "device_id",
            "physical_id",
            "actor_id",
            "role_id",
            "appointment_id",
            "session_id",
            "paired",
            "valid_until",
        }
        and h["protocol"] == "team.parent.v1"
        and h["paired"] is True
        and h["actor_id"] == actor
        and h["role_id"] == role
        and h["machine"] == h["device_id"] == o.body["device"]
        and h["physical_id"] == o.body["physical_id"]
        and _number(h["valid_until"])
        and api._alias(h["session_id"])
        and api._alias(h["appointment_id"])
    )


def _submission(o, claim, member, role, action):
    require(type(claim) is Submission and _number(claim.utc))
    h, f = claim.header, claim.frame
    c = o.context
    participant = c[member]
    job = participant["appointment"]
    actor = c["scope"][member]
    _header(h, o, actor, role)
    require(
        set(participant) == {"appointment", "read_grant"}
        and set(job) == {"appointment_id", "epoch"}
        and h["appointment_id"] == job["appointment_id"]
        and _number(job["epoch"])
        and api._alias(participant["read_grant"])
        and set(f)
        == {"sequence", "session_id", "expected", "now", "context", "statement"}
        and f["expected"] == dict(protocol=_PROTOCOL, action=action)
        and canonical(f["context"]) == canonical(c)
        and _number(f["sequence"])
        and f["sequence"] > 0
        and _number(f["now"])
        and f["now"] < h["valid_until"]
    )
    s = f["statement"]
    require(
        set(s)
        == {
            "source",
            "session_id",
            "revision",
            "sequence",
            "measured_at",
            "observed_at",
            "retain_until",
            "value",
        }
        and s["session_id"] == f["session_id"] == h["session_id"]
        and api._alias(s["source"])
        and s["source"] not in (o.body["reference"], o.body["receipt"])
        and all(
            _number(s[k])
            for k in ("sequence", "observed_at", "retain_until", "revision")
        )
        and s["revision"] == 2
        and s["sequence"] > o.body["sequence"]
        and o.body["observed_at"] < s["observed_at"]
        and max(o.shared_at, c["window"]["from"]) <= s["observed_at"] <= f["now"]
        and f["now"] < s["retain_until"] <= c["window"]["until"]
        and s["measured_at"]
        == datetime.fromtimestamp(claim.utc, timezone.utc).strftime(
            "%Y-%m-%dT%H:%M:%SZ"
        )
    )
    value = s["value"]
    if action == "propose":
        require(canonical(value) == canonical({TeamRuleKey.IDLE.value: 3}))
        value = canonical(value)
    else:
        require(type(value) is bool)
    statement = dict(
        scope=c["scope"], actor=actor, source=s["source"], revision=2, value=value
    )
    provenance = {
        k: s[k] for k in ("sequence", "measured_at", "observed_at", "retain_until")
    }
    return statement, provenance


def _expected(o):
    require(type(o) is Origin)
    c, b = o.context, o.body
    scope = api.Scope(**c["scope"])
    window = c["window"]
    project = c["project"]
    wiki = project["wiki"]
    require(
        set(c)
        == {
            "scope",
            "project",
            "publication",
            "current_revision",
            "window",
            "proposer",
            "reviewer",
        }
        and set(project) == {"project_id", "room_id", "wiki"}
        and set(wiki) == {"owner", "document", "case_id", "purpose"}
        and wiki["purpose"] == "plan"
        and all(
            map(
                api._alias,
                (
                    o.registration["owner"],
                    project["project_id"],
                    project["room_id"],
                    *wiki.values(),
                ),
            )
        )
        and set(window) == {"from", "until"}
        and all(
            _number(n)
            for n in (
                c["publication"],
                c["current_revision"],
                scope.selection,
                window["from"],
                window["until"],
                o.shared_at,
                b["sequence"],
                b["moved_at"],
                b["observed_at"],
                b["selection"],
            )
        )
        and c["current_revision"] == 1
        and c["publication"] > 0
        and all(api._alias(v) for k, v in asdict(scope).items() if k != "selection")
        and scope.proposer != scope.reviewer
        and set(b)
        == {
            "kind",
            "case_id",
            "rule",
            "device",
            "physical_id",
            "registration",
            "grant",
            "selection",
            "reference",
            "receipt",
            "sequence",
            "moved_at",
            "observed_at",
            "regenerated",
        }
        and b["kind"] == "c7.cache-observation.v1"
        and b["rule"] == TeamRuleKey.IDLE.value
        and b["case_id"] == wiki["case_id"]
        and api._alias(b["physical_id"])
        and b["reference"] == scope.evidence
        and api._alias(b["receipt"])
        and b["receipt"] != scope.evidence
        and all(
            b[k] == c["scope"][k]
            for k in ("device", "registration", "grant", "selection")
        )
        and b["sequence"] > 0
        and type(b["regenerated"]) is bool
        and b["moved_at"] < b["observed_at"] <= o.shared_at
    )
    p, a = _submission(o, o.proposal, "proposer", "researcher", "propose")
    r, z = _submission(o, o.review, "reviewer", "reviewer", "review")
    require(
        p["source"] != r["source"]
        and all(
            o.proposal.header[k] != o.review.header[k]
            for k in ("appointment_id", "session_id")
        )
        and c["proposer"]["read_grant"] != c["reviewer"]["read_grant"]
        and a["sequence"] < z["sequence"]
        and a["observed_at"] <= z["observed_at"]
        and o.proposal.frame["now"] <= o.review.frame["now"]
        and o.proposal.utc <= o.review.utc
    )
    proof = dict(
        publication=c["publication"],
        observation=scope.evidence,
        regenerated=b["regenerated"],
        proposal=a,
        review=z,
    )
    return scope, dict(status="ok", proposal=p, review=r, provenance=proof)


def _service(host):
    require(
        isinstance(host, CacheHost)
        and host.book.cache_host is host
        and host._input_thread == get_ident()
    )


def _window(v, instant):
    return (
        set(v) == {"from", "until"}
        and _number(v["from"])
        and _number(v["until"])
        and v["from"] <= instant < v["until"]
    )


def _enrollment(o):
    """Original owner-authorized seats and publication, never a new roster lookup."""
    r, c, t = o.registration, o.consent, o.roster
    b = o.body
    pin = t["publication"]
    version = pin["version"]
    require(
        set(r) == {"id", "owner", "device", "physical_id", "generation", "window"}
        and set(c)
        == {"registration_id", "registration_generation", "generation", "window"}
        and r["id"] == c["registration_id"] == b["registration"]
        and r["generation"] == c["registration_generation"]
        and r["device"] == t["device_id"] == b["device"]
        and r["physical_id"] == b["physical_id"]
        and t["status"] == "ok"
        and t["case_id"] == b["case_id"]
        and set(pin) == {"evidence_id", "version"}
        and pin["evidence_id"] == o.context["publication"]
        and set(version) == {"revision", "digest"}
        and version["revision"] > 0
        and all(
            _number(i)
            for i in (
                r["generation"],
                c["registration_generation"],
                c["generation"],
                pin["evidence_id"],
                version["revision"],
            )
        )
        and canonical(version["digest"])
        == canonical(list(digest(canonical(b).encode()).digest()))
    )
    windows = [r["window"], c["window"]]
    for who, role, claim in (
        ("proposer", "researcher", o.proposal),
        ("reviewer", "reviewer", o.review),
    ):
        (member,) = (
            m
            for m in t["members"]
            if m["role"] == role and m["actor"] == o.context["scope"][who]
        )
        require(
            canonical(member["appointment"]) == canonical(o.context[who]["appointment"])
            and _window(member["window"], claim.frame["statement"]["observed_at"])
            and _window(member["window"], claim.frame["now"])
        )
        windows.append(member["window"])
    require(
        all(
            _window(w, tick)
            for w in windows[:2]
            for tick in (
                b["moved_at"],
                b["observed_at"],
                o.shared_at,
                o.proposal.frame["now"],
                o.review.frame["now"],
            )
        )
    )
    return windows


def _live_checks(host, o, scope, request, current, *, revision=1):
    # Initial receipt is always baseline. Later read-only inspections pin
    # the independently authorized service revision for this one call.
    require(_number(revision) and revision > 0)
    windows = _enrollment(o)
    pinned = canonical(asdict(o))
    identity = None
    elapsed = utc = 0

    def check(action):
        nonlocal identity, elapsed, utc
        _service(host)
        v = deepcopy(current(action))
        require(
            type(v) is Current
            and type(v.origin) is Origin
            and v.ticket == request
            and canonical(asdict(v.origin)) == pinned
            and type(v.access) is api.Access
            and type(v.access.scope) is api.Scope
            and v.access.allowed is True
            and _number(v.access.current)
            and v.access.current == revision
            and canonical(asdict(v.access.scope)) == canonical(asdict(scope))
            and v.access.actor
            == {"propose": scope.proposer, "review": scope.reviewer}.get(action)
        )
        h = v.header
        _header(h, o, o.registration["owner"], "owner")
        owner = (canonical(h), v.deadline)
        require(
            (identity is None or owner == identity)
            and all(_number(n) for n in (v.now, v.utc, v.deadline))
            and elapsed <= v.now < h["valid_until"]
            and all(_window(w, v.now) for w in windows)
            and utc <= v.utc < v.deadline
            and o.context["window"]["from"] <= v.now < o.context["window"]["until"]
            and all(
                claim.frame["now"] <= v.now < claim.frame["statement"]["retain_until"]
                and claim.utc <= v.utc
                and claim.header["session_id"] != h["session_id"]
                for claim in (o.proposal, o.review)
            )
        )
        identity, elapsed, utc = owner, v.now, v.utc
        return v

    return check


def _authorized(check):
    check("propose")
    check("review")
    return check("inspect")


def _inspect(host, o, expected, check, guard, program, workspace, sha256):
    # Each child has a fresh private control pipe. Only the constant inspect
    # marker is written on stdin. Never hold the owner lock across child I/O.
    with guard:
        _authorized(check)
    binary = Path(program).read_bytes()
    require(digest(binary).hexdigest() == sha256)
    with TemporaryDirectory() as scratch:
        pinned = Path(scratch) / "bridge"
        pinned.write_bytes(binary)
        pinned.chmod(0o500)
        for attempt in range(2):
            if attempt:
                require(digest(Path(program).read_bytes()).hexdigest() == sha256)
            with guard:
                live = _authorized(check)
            require(not host.book.depth)
            frame = dict(
                sequence=1,
                session_id=live.header["session_id"],
                expected=_INSPECT,
                now=live.now,
                context=o.context,
                statement=None,
            )
            reply = team_bridge.exchange(
                pinned,
                workspace,
                team_bridge.line(live.header) + team_bridge.line(frame),
                team_bridge.line(_INSPECT),
            )
            require(canonical(reply) == canonical(expected))
    require(digest(Path(program).read_bytes()).hexdigest() == sha256)
    return reply


def _state(book, scope, statements, events, now):
    """Only a matching prefix is resumable. Never import into a later phase."""
    saved = Trial(book, scope.device).read()
    if not saved:
        return 0
    api._pinned(saved, scope, now)
    count = len(saved["events"])
    require(count in (1, 2))
    prefix = dict(
        device=scope.device,
        proposal=scope.proposal,
        proposer=scope.proposer,
        evidence=scope.evidence,
        change={TeamRuleKey.IDLE.value: 3},
        authority=dict(scope=asdict(scope), proposal_source=statements[0].source),
        events=events[:count],
        baseline=1,
        revision=2,
        members={},
        conflict=False,
        sealed=False,
    )
    if count == 2:
        prefix["review"] = dict(
            agent=scope.reviewer,
            agree=statements[1].value,
            revision=2,
            source=statements[1].source,
        )
    require(canonical(saved) == canonical(prefix))
    return count


def _statements(o, scope, pair):
    # The existing Trial stores one source reference per role. Bind the
    # original reference to the whole pair across restart, retaining neither
    # raw sessions nor grants. This fingerprint is never an authorization.
    proof = asdict(o)
    # FD 3 delivery counters are per connection. Only statement.sequence
    # describes the original position among this device's observations.
    for role in ("proposal", "review"):
        del proof[role]["frame"]["sequence"]
    fingerprint = sha(canonical(proof))
    statements = [
        api.Statement(
            scope,
            row["actor"],
            row["source"] + "#" + fingerprint,
            row["revision"],
            row["value"],
        )
        for row in (pair["proposal"], pair["review"])
    ]
    agreed = statements[1].value
    events = [
        dict(action="propose", at=o.proposal.utc, seq=1),
        dict(action="agree" if agreed else "oppose", at=o.review.utc, seq=2),
    ]
    return statements, events


@_hold
def receive(host, *, origin, request, current, guard, program, workspace, sha256):
    """Read twice from the pinned AC binary, then commit each missing statement.

    Pass a local lock shared with cancellation and revocation, and the original
    request ticket. Never call under that lock. Program, digest and workspace
    are authenticated local enrollment inputs, not a caller-controlled path.
    """
    _service(host)
    require(api._alias(request))
    o = deepcopy(origin)
    scope, expected = _expected(o)
    check = _live_checks(host, o, scope, request, current)
    pair = _inspect(host, o, expected, check, guard, program, workspace, sha256)
    statements, events = _statements(o, scope, pair)
    added = 0
    for index, action in enumerate(("propose", "review")):
        with guard:
            live = _authorized(check)
            count = _state(host.book, scope, statements, events, live.utc)
            if count > index:
                continue
            require(count == index)
            result = host.cache_rule(
                action,
                now=events[index]["at"],
                current=lambda purpose: check(purpose).access,
                read=lambda: statements[index],
            )
            require(result is True)
            added += 1
            check(action)
    return Result(added, statements[1].value)
