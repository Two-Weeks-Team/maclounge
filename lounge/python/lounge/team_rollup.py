"""A pure fold of the host's authorized, normalized event projections.

The host binds provenance, registration and device before calling. IDs are
stable source IDs; seq orders records on that device, not network arrivals.
Times are seconds on one clock. A missing metric must not render as zero.
"""

import json
from collections import defaultdict

DAY = 86400
SOURCES = {
    "move": "cache_receipt",
    "empty": "empty_receipt",
    "d3": "empty_consent",
    "readback": "observer",
    "experience": "experience_log",
    "proposal": "proposal_log",
    "model": "model_journal",
    "shown": "iphone_display",
    "decision": "iphone_decision",
    "regen": "regeneration",
    "coverage": "continuous_observation",
    "trial": "cache_trial",
}


def _text(value):
    return isinstance(value, str) and value != "" and value == value.strip()


def _count(value):
    return type(value) is int and value >= 0


def _time(row):
    return row["at"], row["seq"]


def _index(events, device, registration, phone, start, end, as_of):
    """Reject ambiguous sources rather than selecting the last arriving copy."""
    bad = set()
    by_seq, by_id = {}, {}
    for row in events:
        if row.get("device") != device or row.get("registration") != registration:
            continue
        k = row.get("kind")
        if not _text(k) or k not in SOURCES:
            continue
        if k in ("shown", "decision", "d3") and row.get("phone") != phone:
            continue
        if type(row.get("at")) is not int:
            bad.add(k)
            continue
        if row["at"] > as_of:
            continue
        if k == "trial" and not start <= row["at"] <= end:
            continue
        if (
            k in ("model", "empty", "decision", "readback")
            and not start <= row["at"] < end
        ):
            continue
        if k in ("coverage", "regen") and not _text(row.get("move")):
            bad.add(k)
            continue
        seq = row.get("seq")
        if (
            not _count(seq)
            or not _text(row.get("id"))
            or row.get("source") != SOURCES[k]
        ):
            bad.add(k)
            continue
        # Preserve repeated displays of the same card. A replay of a source
        # record under another sequence number keeps its earliest sequence.
        try:
            signature = json.dumps(
                {a: b for a, b in row.items() if a != "seq"},
                sort_keys=True,
                allow_nan=False,
            )
        except (TypeError, ValueError):
            bad.add(k)
            continue
        other_kind, old = by_seq.setdefault(seq, (k, signature))
        if old != signature:
            bad.update((k, other_kind))
        # A trial can progress while the period is open. Conflicting states
        # at the same measurement time are not an authoritative snapshot.
        occurrence = {"shown": seq, "trial": row["at"]}.get(k)
        key = (k, row["id"], occurrence)
        original, prior = by_id.setdefault(key, (signature, row))
        if original != signature:
            bad.add(k)
        elif prior["seq"] > seq:
            by_id[key] = (signature, row)
    groups = defaultdict(list)
    for _, row in sorted(by_id.values(), key=lambda pair: _time(pair[1])):
        if row["kind"] not in bad:
            groups[row["kind"]].append(row)
    return groups, bad


def _storage(groups, inside, earned, evidence):
    moves = {
        m["id"]: m
        for m in groups["move"]
        if m.get("completed") is True
        and "receipt_rows" not in m
        and _text(m.get("volume"))
        and _text(m.get("item"))
    }
    # Whole C4 receipts can span several folders. Never use the aggregate
    # to match a single-item read-back or a separate empty authorization.
    period = [
        m
        for m in groups["move"]
        if inside(m)
        and (
            m["id"] in moves
            or (
                m.get("completed") is True
                and type(m.get("receipt_rows")) is int
                and m["receipt_rows"] > 0
            )
        )
    ]
    evidence["move_ids"] = [m["id"] for m in period]
    if period and all(_count(m.get("allocated_bytes")) for m in period):
        evidence["moved_bytes"] = sum(m["allocated_bytes"] for m in period)
    evidence["readback_free_bytes"] = {
        o["id"]: o["free_bytes"]
        for o in groups["readback"]
        if inside(o)
        and _text(o.get("move"))
        and (m := moves.get(o["move"]))
        and o.get("volume") == m["volume"]
        and _text(o.get("observer"))
        and _count(o.get("free_bytes"))
        and _time(m) < _time(o)
    }

    grants = {g["id"]: g for g in groups["d3"] if g.get("approved") is True}
    empties = [e for e in groups["empty"] if inside(e)]
    deltas, links, used = {}, {}, set()
    for e in empties:
        if not _text(e.get("move")) or not _text(e.get("separate_approval")):
            continue
        m, g = moves.get(e["move"]), grants.get(e["separate_approval"])
        if not m or not g or not _time(m) < _time(g) < _time(e):
            continue
        if (
            e.get("completed") is not True
            or g.get("empty") != e["id"]
            or g.get("move") != m["id"]
            or g["id"] == m.get("approval")
            or not all(e.get(k) == g.get(k) == m[k] for k in ("volume", "item"))
            or e.get("before_volume") != m["volume"]
            or e.get("after_volume") != m["volume"]
            or not _count(e.get("before_bytes"))
            or not _count(e.get("after_bytes"))
            or m["id"] in used
        ):
            continue
        used.add(m["id"])
        deltas[e["id"]] = e["after_bytes"] - e["before_bytes"]
        links[e["id"]] = [m["id"], g["id"]]
    evidence.update(empty_delta_bytes=deltas, empty_links=links)
    if empties and len(empties) == len(deltas):
        earned["empty_delta_bytes"] = sum(deltas.values())
    return period


def _citations(groups, inside, earned, evidence, bad):
    history = {
        h["id"]: h
        for h in groups["experience"]
        if h.get("authorized") is True
        and _text(h.get("agent"))
        and _text(h.get("role"))
    }
    proposals = [p for p in groups["proposal"] if inside(p)]
    refs = {}
    for p in proposals:
        cited = p.get("experience_refs")
        if not isinstance(cited, list) or not all(map(_text, cited)):
            return
        valid = sorted(
            {key for key in cited if key in history and _time(history[key]) < _time(p)}
        )
        if valid:
            refs[p["id"]] = valid
    if proposals and "experience" not in bad:
        earned["citing_proposals"] = len(refs)
        evidence.update(citations=list(refs), cited_experiences=refs)


def _attempts(groups, inside, spent, evidence):
    # Journal rows already denote admitted attempts. If an adapter also
    # supplies a status, never count a budget refusal as a request.
    rows = [
        m
        for m in groups["model"]
        if inside(m) and m.get("attempt", "sent") in ("sent", "failed", "retry")
    ]
    if not rows or not all(_text(m.get("model")) for m in rows):
        return
    evidence["attempts"] = [m["id"] for m in rows]
    spent["model_requests"] = len(rows)
    if all(_count(m.get("input_bytes")) for m in rows):
        spent["model_input_bytes"] = sum(m["input_bytes"] for m in rows)


def _decisions(groups, inside, proposals, spent, evidence):
    def card(row):
        return tuple(row.get(k) for k in ("id", "generation", "digest", "proposal"))

    shown = {}
    for row in groups["shown"]:
        if all(map(_text, card(row))):
            shown.setdefault(card(row), row)
    choices = [
        d
        for d in groups["decision"]
        if inside(d) and d.get("outcome") in ("approve", "reject")
    ]
    if not choices:
        return
    seconds, displays, rejected = {}, {}, set()
    for d in choices:
        if not all(map(_text, card(d))):
            return
        key = d["proposal"]
        if key not in proposals or _time(proposals[key]) >= _time(d):
            return
        if d["outcome"] == "reject":
            rejected.add(key)
        first = shown.get(card(d))
        if first and _time(proposals[key]) < _time(first) < _time(d):
            seconds[d["id"]] = d["at"] - first["at"]
            displays[d["id"]] = first["seq"]
    evidence.update(
        rejected=sorted(rejected),
        seconds=seconds,
        first_display_seq=displays,
        decision_proposals={d["id"]: d["proposal"] for d in choices},
    )
    spent["rejected_proposals"] = len(rejected)
    if len(seconds) == len(choices):
        spent["iphone_seconds"] = sum(seconds.values())


def bad_proposals(rejected, regenerated):
    return sorted(set(rejected).union(regenerated))


def _follow(groups, moves, proposals, as_of, spent, evidence, bad):
    # Membership follows the move, even if a later query finishes observation.
    follow = defaultdict(list)
    for kind in ("regen", "coverage"):
        for row in groups[kind]:
            follow[row["move"]].append(row)
    mature, pending, missing, regenerated = [], [], [], set()
    proof = {}
    for m in moves:
        key, proposal = m["id"], m.get("proposal")
        end = m["at"] + DAY
        if m.get("observation_invalid") is True:
            missing.append(key)
            continue
        if as_of < end:
            pending.append(key)
            continue
        rows = follow[key]
        if (
            bad & {"coverage", "regen"}
            or not _text(proposal)
            or proposal not in proposals
            or _time(proposals[proposal]) >= _time(m)
            or any(
                _time(r) <= _time(m)
                or r.get("reliable", True) is not True
                or (r["kind"] == "coverage" and r.get("continuous", True) is not True)
                for r in rows
            )
        ):
            missing.append(key)
            continue
        coverage = next(
            (r for r in rows if r["kind"] == "coverage" and r["at"] >= end), None
        )
        if not coverage:
            missing.append(key)
            continue
        mature.append(key)
        proof[key] = [coverage["id"]]
        first = next((r for r in rows if r["kind"] == "regen" and r["at"] < end), None)
        if first:
            proof[key].append(first["id"])
            regenerated.add(proposal)
    evidence.update(
        mature_move_ids=mature,
        pending_moves=pending,
        missing_moves=missing,
        observation_ids=proof,
    )
    if mature:
        evidence["regen"] = sorted(regenerated)
        spent["regenerated_proposals_observed"] = len(regenerated)
        if "rejected" in evidence:
            union = bad_proposals(evidence["rejected"], regenerated)
            evidence["bad_union"] = union
            spent["bad_proposals_observed"] = len(union)


def rollup(events, *, device, registration, phone, start, as_of, end=None):
    """Pass only authenticated projections. The period is [start,end);
    as_of is inclusive for follow-up and the separate trial status."""
    if not all(map(_text, (device, registration, phone))) or type(start) is not int:
        raise ValueError("scope")
    end = start + 7 * DAY if end is None else end
    if type(as_of) is not int or type(end) is not int or not start < end <= as_of:
        raise ValueError("period")
    groups, bad = _index(events, device, registration, phone, start, end, as_of)

    def inside(row):
        return start <= row["at"] < end

    earned, spent, evidence = {}, {}, {}
    moves = _storage(groups, inside, earned, evidence)
    proposals = {p["id"]: p for p in groups["proposal"]}
    _citations(groups, inside, earned, evidence, bad)
    _attempts(groups, inside, spent, evidence)
    _decisions(groups, inside, proposals, spent, evidence)
    _follow(groups, moves, proposals, as_of, spent, evidence, bad)
    # C8's observed proposals are never a C7 trial population.
    trial = None
    if len({item["id"] for item in groups["trial"]}) == 1:
        row = groups["trial"][-1]
        if (
            row["at"] >= start
            and row.get("state") in ("running", "pending_24h", "unknown")
            and row.get("verdict") is None
        ):
            trial = dict(state=row["state"], verdict=None)
            evidence["trial_id"] = row["id"]
    return dict(
        device=device,
        registration=registration,
        phone=phone,
        start=start,
        end=end,
        as_of=as_of,
        earned=earned,
        spent=spent,
        evidence=evidence,
        trial=trial,
        conflicts=sorted(bad),
    )
