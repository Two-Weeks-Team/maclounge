"""Local C7 controls on CacheHost's own Core, never on the phone or tool bus.

The paired provider must serialize revocation, authenticate the appointed agent
for each statement and supply fresh original records, including an independently
attested common device order. Aliases are not credentials. A missing fact holds
the operation. No actions or policy changes are applied outside the trial row.
"""

from copy import deepcopy
from dataclasses import asdict, dataclass
from uuid import UUID

from cottage.core import canonical, sha
from . import cache_followup as followup
from .cache_survey import Binding, project
from .cache_trial import DAY, Past, Trial, preview, require, text


@dataclass(frozen=True)
class Scope:
    device: str
    registration: str
    grant: str  # changes on withdrawal, including off/on with identical choices
    selection: int
    proposal: str
    evidence: str
    proposer: str
    reviewer: str


@dataclass(frozen=True)
class Access:
    scope: Scope
    current: int  # service revision, not effective days or a requested version
    allowed: bool
    actor: str | None  # authenticated agent for propose/review only


@dataclass(frozen=True)
class Statement:
    scope: Scope
    actor: str
    source: str  # original contribution reference
    revision: int
    value: str | bool


@dataclass(frozen=True)
class Entry:
    device: str
    registration: str
    grant: str
    audit: dict  # original proposed candidate, not its current age
    record: dict  # CacheRecord.trialReceipt, one successful whole C4 receipt
    watch: followup.Watch | None


@dataclass(frozen=True)
class Feed:
    scope: Scope
    rows: tuple[Entry, ...]
    complete: bool  # both move manifests, never a claim about coverage


def _alias(value):
    return (
        text(value) and value.isprintable() and "/" not in value and "\\" not in value
    )


def _access(host, action, current):
    require(host.book.cache_host is host)
    live = deepcopy(current(action))
    require(
        isinstance(live, Access)
        and live.allowed is True
        and type(live.current) is int
        and live.current > 0
        and isinstance(live.scope, Scope)
    )
    s = live.scope
    require(
        all(
            map(
                _alias,
                (
                    s.device,
                    s.registration,
                    s.grant,
                    s.proposal,
                    s.evidence,
                    s.proposer,
                    s.reviewer,
                ),
            )
        )
        and type(s.selection) is int
        and s.selection >= 0
        and s.proposer != s.reviewer
        and live.actor == {"propose": s.proposer, "review": s.reviewer}.get(action)
    )
    return live


def _receipt(s, entry, *, historical):
    require(
        isinstance(entry, Entry)
        and (entry.device, entry.registration, entry.grant)
        == (s.device, s.registration, s.grant)
    )
    a, r = entry.audit, entry.record
    sample, proposed, moved = r["sample"], r["proposed"], r["moved"]
    require(
        set(r) == {"sample", "proposed", "moved", "through"}
        and set(proposed) == set(moved) == {"seq", "at"}
        and set(sample)
        == {"offer", "selectionRevision", "allocatedBytes", "rows", "interrupted"}
        and set(a)
        == {
            "offer",
            "selectionRevision",
            "proposedAt",
            "proposalSeq",
            "version",
            "allocatedBytes",
            "idleSeconds",
        }
        and a["offer"] == str(UUID(a["offer"])).upper() == sample["offer"]
        and all(type(v) is int for k, v in a.items() if k != "offer")
        and a["selectionRevision"] == s.selection
        and (a["proposalSeq"], a["proposedAt"]) == (proposed["seq"], proposed["at"])
        and a["allocatedBytes"] == sample["allocatedBytes"]
        and a["version"] in (1, 2)
        and type(r["through"]) is int
        and moved["seq"] <= r["through"]
    )
    if entry.watch is not None:
        require(_alias(entry.watch.ref))
        if entry.watch.first is not None:
            require(_alias(entry.watch.first[2]))
    # Simulation uses earlier, unfiltered surveys. The actual comparison
    # requires the candidate to have passed the recorded rule at proposal.
    if historical:
        require(a["version"] == 1 and a["idleSeconds"] >= 0)
    else:
        require(a["idleSeconds"] >= (7 if a["version"] == 1 else 3) * DAY)
    row = followup.Receipt(
        s.device,
        s.registration,
        a["offer"],
        s.selection,
        a["version"],
        moved["seq"],
        moved["at"],
        proposed["seq"],
        proposed["at"],
        sample,
        entry.watch,
        audit_ref=sha(canonical(a)),
    )
    return row


def _records(s, feed, *, historical=False):
    require(
        isinstance(feed, Feed)
        and feed.scope == s
        and type(feed.complete) is bool
        and isinstance(feed.rows, tuple)
    )
    unique = {}
    for entry in feed.rows:
        row = _receipt(s, entry, historical=historical)
        require(unique.setdefault(row.offer, row) == row)
    return tuple(unique[k] for k in sorted(unique))


def _history(s, feed, now):
    rows = _records(s, feed, historical=True)
    require(feed.complete)
    ages = {e.audit["offer"]: e.audit["idleSeconds"] for e in feed.rows}
    history, members = [], {}
    for row in rows:
        m = followup._member(row, now)
        require(m.reliable and m.through is not None and m.through >= m.moved + DAY)
        members[m.id] = asdict(m)
        history.append(
            Past(
                m.id,
                m.device,
                ages[m.id],
                m.origin["allocated"],
                True,
                None if m.first is None else m.first - m.moved,
                complete=True,
                ordered=m.ordered,
            )
        )
    followup.ordered_events({"members": members})
    # A history receipt also present in either live window must still be
    # the same approved candidate and completed observation after restart.
    proof = dict(
        records={key: sha(canonical(m)) for key, m in members.items()},
        preview=sha(canonical(preview(s.device, history))),
    )
    return history, proof


def _apply(trial, state, action, now, live, value):
    s = live.scope
    if action in ("propose", "review"):
        require(
            isinstance(value, Statement)
            and value.scope == s
            and value.actor == live.actor
            and _alias(value.source)
            and type(value.revision) is int
            and value.revision == 2
        )
        if action == "propose":
            require(type(value.value) is str)
            return trial.propose(
                value.value,
                s.proposal,
                s.proposer,
                s.evidence,
                now,
                authority=dict(scope=asdict(s), proposal_source=value.source),
            )
        require(value.source != state["authority"]["proposal_source"])
        return trial.review(
            s.proposal,
            value.revision,
            s.reviewer,
            value.value,
            now,
            source=value.source,
        )
    if action in ("simulate", "activate"):
        history, proof = _history(s, value, now)
        if action == "simulate":
            return trial.simulate(
                s.proposal, s.evidence, live.current, history, now, proof=proof
            )
        require(
            state["history_proof"] == proof
            and state["preview"] == preview(s.device, history)
        )
        return trial.activate(s.proposal, live.current, now)
    if action == "observe":
        rows = _records(s, value)
        prior = state["history_proof"]["records"]
        for r in rows:
            # A trial-version offer cannot predate the policy that selected it,
            # even when its movement finished just inside the new window.
            if r.version == 2:
                require(r.proposed >= state["start"])
            if r.offer in prior:
                member = asdict(followup._member(r, now))
                require(sha(canonical(member)) == prior[r.offer])
        feed = followup.Snapshot(
            s.device,
            s.registration,
            s.proposal,
            s.evidence,
            live.current,
            rows,
            value.complete,
        )
        return followup.resume(trial, now, lambda *_: feed)
    binding = Binding(
        s.device,
        s.registration,
        s.grant,
        s.selection,
        s.proposal,
        s.evidence,
        live.current,
        state["events"][-1]["seq"],
    )
    return project(
        trial, now, lambda *_: (binding, state["authority"]["scope"]["registration"])
    )


def _pinned(state, s, now):
    authority = state["authority"]
    require(
        authority["scope"] == asdict(s)
        and _alias(authority["proposal_source"])
        and state["proposer"] == s.proposer
        and state["proposal"] == s.proposal
        and state["evidence"] == s.evidence
    )
    log = state["events"]
    require(
        now >= log[-1]["at"]
        and all(
            event["seq"] == n
            and type(event["at"]) is int
            and (n == 1 or event["at"] >= log[n - 2]["at"])
            for n, event in enumerate(log, 1)
        )
    )
    expected = ["propose"]
    if "review" in state:
        review = state["review"]
        require(
            review["agent"] == s.reviewer
            and _alias(review["source"])
            and review["source"] != authority["proposal_source"]
            and type(review["agree"]) is bool
            and review["revision"] == 2
        )
        expected.append("agree" if review["agree"] else "oppose")
    if "preview" in state:
        proof = state["history_proof"]
        require(
            expected[-1] == "agree"
            and proof["records"]
            and proof["preview"] == sha(canonical(state["preview"]))
        )
        expected.append("simulate")
    if "start" in state:
        require(
            expected[-1] == "simulate"
            and log[3]["at"] == state["start"]
            and state["last"] == log[-1]["at"]
        )
        expected.append("activate")
    actions = [e["action"] for e in log]
    require(actions[: len(expected)] == expected)
    if "verdict" in state:
        require(
            state["sealed"]
            and state["verdict"]["decision"] == actions[-1]
            and actions[-1] in ("rollback", "keep")
        )
        actions.pop()
    require(all(action == "observe" for action in actions[len(expected) :]))


def transact(host, action, *, now, current, read):
    """Use within the live cache_inputs callback. Current revalidates each
    purpose, version and grant. Read returns only the exact local statement or
    feed for that purpose. A project call is read-only. Never replay the
    historical verdict as a settings command.
    """
    require(
        action in ("propose", "review", "simulate", "activate", "observe", "project")
    )
    require(type(now) is int)
    with host.book.tx():
        require(host.book.depth == 1)
        live = _access(host, action, current)
        s = live.scope
        trial = Trial(host.book, s.device)
        state = trial.read()
        if state:
            _pinned(state, s, now)
        else:
            require(action == "propose")
        if action not in ("project", "observe"):
            require(live.current == 1 and (not state or "start" not in state))
        if action == "observe" and "verdict" in state:
            rollback = state["verdict"]["decision"] == "rollback"
            require(live.current == (1 if rollback else 2))
        if action == "observe" and live.current != 2 and "verdict" not in state:
            # A different active revision ends this trial's authority. Never
            # resurrect it even if the previous version number returns.
            trial.assess(live.current, now, ())
            result = None
        else:
            require(not state or not state.get("superseded"))
            data = None if action == "project" else deepcopy(read())
            result = _apply(trial, state, action, now, live, data)
            if action != "project":
                require(data == read())
        require(_access(host, action, current) == live)
    return result
