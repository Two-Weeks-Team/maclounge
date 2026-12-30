"""One device's cache survey trial. The host supplies authenticated identities,
a full membership watermark and already permitted records, never executable actions.
Times are whole elapsed seconds on a common persistent clock. No wall clock here.
"""

import json
from dataclasses import asdict, dataclass
from enum import Enum

DAY = 86400
WEEK = 7 * DAY
NS = "cache_survey_trial"


class TeamRuleKey(Enum):
    IDLE = "cache.min_idle_days"


def require(condition):
    if not condition:
        raise ValueError("invalid cache trial evidence or transition")


def text(value):
    return isinstance(value, str) and bool(value) and value == value.strip()


def decode(payload):
    def one(pairs):
        require(len(pairs) == 1)
        return dict(pairs)

    change = json.loads(payload, object_pairs_hook=one)
    key = TeamRuleKey.IDLE.value
    require(
        isinstance(change, dict) and type(change.get(key)) is int and change[key] == 3
    )
    return change


@dataclass(frozen=True)
class Past:
    id: str
    device: str
    idle: int
    allocated: int
    ready: bool
    # Completed historical follow-up only. None means confirmed no regeneration.
    delay: int | None
    complete: bool = False
    ordered: bool = False


def preview(device, history):
    unique = {}
    for item in history:
        require(text(item.device))
        if item.device != device:
            continue
        require(text(item.id) and unique.setdefault(item.id, item) == item)
        if item.ready is False:
            continue
        require(item.ready is True and item.complete is True)
        require(all(type(n) is int and n >= 0 for n in (item.idle, item.allocated)))
        require(
            item.delay is None
            or (
                type(item.delay) is int
                and (item.delay > 0 or (item.delay == 0 and item.ordered is True))
            )
        )
    result = []
    for days in (7, 3):
        rows = [r for r in unique.values() if r.ready and r.idle >= days * DAY]
        require(rows)
        result.append(
            dict(
                days=days,
                ids=sorted(r.id for r in rows),
                candidates=len(rows),
                bytes=sum(r.allocated for r in rows),
                regenerated=sum(r.delay is not None and r.delay < DAY for r in rows),
            )
        )
    return result


@dataclass(frozen=True)
class Move:
    """One successful move receipt. Through is continuous coverage.
    First is a proven new creation only, never restoration. A gap or ambiguous
    provenance must stop coverage or set reliable=False.
    """

    id: str
    device: str
    seq: int
    version: int
    moved: int
    first: int | None
    through: int | None
    ordered: bool = False
    reliable: bool = True


@dataclass(frozen=True)
class Observation:
    """Trusted host snapshot from the same transaction, not a client payload."""

    device: str
    proposal: str
    evidence: str
    current: int
    receipts: tuple[Move, ...]
    complete: bool = False


def merge(state, rows, now):
    members = state["members"]
    start, end = state["start"], state["end"]
    seqs = {v["seq"]: k for k, v in members.items()}
    outside = set()
    for row in rows:
        require(text(row.device))
        if row.device != state["device"]:
            continue
        require(type(row.moved) is int and row.moved <= now)
        require(text(row.id))
        if not start - WEEK <= row.moved < end:
            if row.id in members:
                state["conflict"] = True
                members[row.id]["reliable"] = False
            outside.add(row.id)
            continue
        expected = 1 if row.moved < start else 2
        require(type(row.seq) is int and row.seq > 0)
        old = members.get(row.id)
        owner = seqs.get(row.seq)
        if (
            row.id in outside
            or type(row.version) is not int
            or row.version != expected
            or (owner is not None and owner != row.id)
            or (old and (old["seq"], old["moved"]) != (row.seq, row.moved))
        ):
            state["conflict"] = True
            for key in (row.id, owner):
                if key in members:
                    members[key]["reliable"] = False
            continue
        if old is None and state["sealed"]:
            # Never admit a late member after the close. Incomplete manifest.
            state["conflict"] = True
            continue
        seqs[row.seq] = row.id
        through, first = row.through, row.first
        valid = row.reliable is True and (
            (through is None and first is None)
            or (
                type(through) is int
                and row.moved <= through <= now
                and (
                    first is None
                    or (
                        type(first) is int
                        and row.moved <= first <= through
                        and (first > row.moved or row.ordered is True)
                    )
                )
            )
        )
        if not valid:
            members[row.id] = dict(
                asdict(row), reliable=False, through=None, first=None
            )
            continue
        if old:
            if not old["reliable"]:
                continue
            a, b = old["through"], through
            # Even on reopening a previously sealed ledger, only receipts
            # immature at close can finish follow-up. Never fill an expired gap.
            maturity = row.moved + DAY
            if state["sealed"] and maturity <= end and (a is None or a < maturity):
                continue
            if a is not None and b is not None:
                # Equal or shorter snapshots must agree on all shared coverage.
                limit = min(a, b)
                hits = [
                    x if x is not None and x <= limit else None
                    for x in (old["first"], first)
                ]
                if hits[0] != hits[1]:
                    old["reliable"] = False
                    continue
            if b is None or (a is not None and a >= b):
                continue
        members[row.id] = asdict(row)


def tally(state, version, now):
    hits = total = 0
    missing, unripe = [], []
    for key, row in sorted(state["members"].items()):
        if row["version"] != version:
            continue
        maturity = row["moved"] + DAY
        if not row["reliable"]:
            missing.append(key)
        elif now < maturity:
            unripe.append(key)
        elif row["through"] is None or row["through"] < maturity:
            missing.append(key)
        else:
            total += 1
            hits += row["first"] is not None and row["first"] < maturity
    return dict(rate=[hits, total] if total else None, missing=missing, unripe=unripe)


class Trial:
    """One bounded 1 -> 2 trial per Mac. Only the trusted host calls these
    operations; pass the current rule revision inside the same ledger transaction.
    """

    def __init__(self, ledger, device):
        require(text(device))
        self.db, self.device = ledger, device

    def read(self):
        rows = self.db.q(
            "SELECT data FROM store_items WHERE ns=? AND key=?", NS, self.device
        )
        if not rows:
            return None
        state = json.loads(rows[0][0])
        require(
            state["device"] == self.device
            and state["change"] == {TeamRuleKey.IDLE.value: 3}
        )
        require(state["baseline"] == 1 and state["revision"] == 2)
        if "start" in state:
            review = state.get("review") or {}
            require(
                review.get("agree") is True
                and review.get("revision") == 2
                and text(review.get("agent"))
                and review["agent"] != state["proposer"]
                and text(state["evidence"])
                and len(state.get("preview", [])) == 2
                and state["end"] == state["start"] + WEEK
            )
        return state

    def _save(self, state, action, now):
        log = state["events"]
        require(type(now) is int and (not log or now >= log[-1]["at"]))
        log.append(dict(seq=len(log) + 1, at=now, action=action))
        self.db.q(
            "INSERT OR REPLACE INTO store_items(ns,key,data) VALUES(?,?,?)",
            NS,
            self.device,
            json.dumps(state, sort_keys=True, allow_nan=False),
        )

    def propose(self, payload, proposal, agent, evidence, now, *, authority=None):
        change = decode(payload)
        require(all(map(text, (proposal, agent, evidence))))
        with self.db.tx():
            existing = self.read()
            if existing:
                require(
                    existing["evidence"] == evidence
                    and existing.get("authority") == authority
                )
                return False
            self._save(
                dict(
                    device=self.device,
                    proposal=proposal,
                    change=change,
                    proposer=agent,
                    evidence=evidence,
                    authority=authority,
                    events=[],
                    baseline=1,
                    revision=2,
                    members={},
                    conflict=False,
                    sealed=False,
                ),
                "propose",
                now,
            )
            return True

    def _proposal(self, proposal):
        state = self.read()
        require(state and state["proposal"] == proposal)
        return state

    def review(self, proposal, revision, reviewer, agree, now, *, source=None):
        with self.db.tx():
            state = self._proposal(proposal)
            require(
                text(reviewer) and reviewer != state["proposer"] and type(agree) is bool
            )
            require(type(revision) is int and revision == state["revision"])
            review = dict(agent=reviewer, agree=agree, revision=revision)
            if source is not None:
                review["source"] = source
            if "review" in state:
                require(state["review"] == review)
                return False
            require(state["events"][-1]["action"] == "propose")
            state["review"] = review
            self._save(state, "agree" if agree else "oppose", now)
            return True

    def simulate(self, proposal, evidence, version, history, now, *, proof=None):
        with self.db.tx():
            state = self._proposal(proposal)
            require(
                type(version) is int
                and version == state["baseline"]
                and evidence == state["evidence"]
            )
            if "preview" in state:
                require(
                    state.get("history_proof") == proof
                    and state["preview"] == preview(self.device, history)
                )
                return state["preview"]
            require(state["events"][-1]["action"] == "agree")
            state["preview"] = preview(self.device, history)
            if proof is not None:
                state["history_proof"] = proof
            self._save(state, "simulate", now)
            return state["preview"]

    def activate(self, proposal, current, now):
        with self.db.tx():
            state = self._proposal(proposal)
            require(
                type(current) is int
                and current == state["baseline"]
                and type(now) is int
            )
            if "start" in state:
                return False
            require(state["events"][-1]["action"] == "simulate")
            state.update(start=now, end=now + WEEK, last=now)
            self._save(state, "activate", now)
            return True

    def resume(self, now, inspect):
        """Inspect local records under Core.tx. Return a projection, never a command.

        A stored verdict is historical even when the host has moved on. Only a
        matching revision can supply a survey. No second settings store is needed.
        """
        with self.db.tx():
            state = self.read()
            require(state and "start" in state)
            require(type(now) is int and now >= state["last"])
            snapshot = inspect(self.db, self.device)
            require(
                isinstance(snapshot, Observation)
                and snapshot.device == self.device
                and snapshot.proposal == state["proposal"]
                and snapshot.evidence == state["evidence"]
                and type(snapshot.current) is int
                and snapshot.current > 0
            )
            report = self.assess(
                snapshot.current, now, snapshot.receipts, complete=snapshot.complete
            )
            rollback = report["decision"] == "rollback"
            first = rollback and "verdict" not in state
            current = state["baseline"] if first else snapshot.current
            survey = self.survey(now, current=current)
            return dict(
                report=report,
                rolled_back=first,
                version=current if survey else None,
                survey=survey,
            )

    def assess(self, current, now, receipts, *, complete=False):
        """Tick on observations and at close. Complete certifies membership in
        BOTH windows, not 24h coverage. After closing only known receipts mature.
        """
        with self.db.tx():
            state = self.read()
            require(state and "start" in state)
            if "verdict" in state:
                return state["verdict"]
            require(type(now) is int and now >= state["last"])
            previous = json.dumps(state, sort_keys=True)
            if type(current) is not int or current != state["revision"]:
                state["superseded"] = True
            if not state.get("superseded"):
                merge(state, receipts, now)
            if now >= state["end"] and not state["sealed"]:
                state["sealed"] = True
                state["conflict"] |= complete is not True
            before, after = (tally(state, v, now) for v in (1, 2))
            before.update(version=1, start=state["start"] - WEEK, end=state["start"])
            after.update(version=2, start=state["start"], end=state["end"])
            report = dict(
                device=self.device,
                before=before,
                after=after,
                decision=None,
                at=now,
                conflict=state["conflict"],
                superseded=state.get("superseded", False),
            )
            if (
                state["sealed"]
                and not report["conflict"]
                and not report["superseded"]
                and all(
                    x["rate"] and not x["missing"] and not x["unripe"]
                    for x in (before, after)
                )
            ):
                a, b = before["rate"]
                x, y = after["rate"]
                report["decision"] = "rollback" if x * b > a * y else "keep"
                state["verdict"] = report
            if json.dumps(state, sort_keys=True) != previous:
                # Polling the same evidence is not another measurement.
                state["last"] = now
                self._save(state, report["decision"] or "observe", now)
            return report

    def survey(self, now, *, current):
        """Return a time-bound filter for this survey, never an execution policy.
        Current is the trial revision, even while awaiting the last observation.
        """
        state = self.read()
        require(type(now) is int)
        version, outcome = 1, None
        if state and "start" in state:
            if state.get("superseded") or now < state["last"]:
                return None
            outcome = state.get("verdict", {}).get("decision")
            version = 1 if outcome == "rollback" else 2
        if type(current) is not int or current != version:
            return None
        active = version == 2 and (now < state["end"] or outcome == "keep")
        return dict(
            device=self.device,
            key=TeamRuleKey.IDLE.value,
            version=2 if active else 1,
            days=3 if active else 7,
            at=now,
        )
