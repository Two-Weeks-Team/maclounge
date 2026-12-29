"""Trusted, local C5 join. No task delivery, device discovery or permission grants.

The authenticated host serializes revocation with use. Supply immutable plan pins
and *live* authorization, never claims from a phone or a previous child response.
Observe separately after a committed move. Never probe on a routing lookup.
"""

from copy import deepcopy

from cottage.core import canonical
from . import cache_assignment as assignment, cache_contribution as cc, cache_observer as obs
from .cache_move_bridge import move_grant
from .cache_parent import _hold, _require


def _move(parent, current, later=False):
    grant = move_grant(parent.book, current=current, later=later)
    _require(grant and grant["plan"] == parent.scope["target"]["plan"])
    return grant


@_hold
def observe_move(parent, *, current, observer, now):
    """current() supplies the live move_grant host including observer authority.
    Import only a bound completed row. A missing reading can be retried separately.
    """
    book = parent.book
    _require(not parent.legacy_version_only)
    parent._target(parent.scope["target"], parent.scope, "publication")
    close = parent._committed()
    grant = _move(parent, current)
    r = grant["receipt"]

    def live():
        _require(parent._committed() == close and _move(parent, current) == grant)
        return grant

    # Do not import on behalf of a missing or non-independent reader.
    _require(
        getattr(observer, "mac", None) == r["mac"]
        and getattr(observer, "actor", None) == grant["observer"]
        and grant["observer"]
        not in {r["actor"], *(w["actor_id"] for w in parent.scope["writers"].values())}
    )
    proof = cc.record_move(book, current=live)
    _require(proof)
    request = dict(
        ref={k: r[k] for k in (*obs.FIELDS, "revision")},
        lookup=r["receipt"],
        seq=r["seq"] + 1,
    )
    return obs.read_back(
        book, request, observer=observer, current=lambda: dict(live(), evidence=proof), now=now
    )


class AssignmentParent:
    """origins maps each prior event to (CacheParent on this Core, live C4 provider).

    The provider for a prior event is a ledger-only citation (live_row with
    later=True): the following task cites what was already read and recorded,
    without moving or reading that row again. A first reading recorded only
    after the following offer, a put-back row, or a withdrawn grant holds.
    An explicit empty citation set from the owner means no usable experience
    for that event; an unavailable answer holds the whole selection.

    current() verifies allowed, physical_id, following, following_publication,
    immutable proposal time at (UTC ms), roles, denied, and the complete list
    of authorized prior event IDs (origins). [] means verified no history.
    A missing provider or an unresolved expected observation means hold.
    """

    def __init__(self, book, *, current, origins):
        self.book, self.current, self.origins = (
            book,
            current,
            dict(origins) if origins is not None else None,
        )

    def _scope(self):
        s = deepcopy(self.current())
        _require(s["allowed"] is True and obs._id(s["physical_id"]))
        plan = s["following"]["plan"]
        pin = s["following_publication"]
        _require(
            cc._plan(plan)
            and obs._count(s["at"])
            and obs._count(pin["evidence_id"])
            and pin["evidence_id"] > 0
            and canonical(pin["version"]) == canonical(s["following"]["source"])
        )
        _require(
            self.origins is not None
            and assignment._ids(s["origins"])
            and sorted(s["origins"]) == sorted(self.origins)
        )
        _require(self.book.q("SELECT 1 FROM events WHERE id=?", plan["event"]))
        return {
            k: s[k]
            for k in (
                "physical_id",
                "following",
                "following_publication",
                "at",
                "roles",
                "denied",
                "origins",
            )
        }

    def _resolve(self, operation):
        scope = self._scope()
        plan = scope["following"]["plan"]
        checked = []
        # CacheParent cannot query a child inside Core.tx. Fetch fresh references
        # first, then recheck the parent grants around the local ledger operation.
        for event, (parent, row) in self.origins.items():
            _require(parent.book is self.book and not parent.legacy_version_only)
            start = parent._live("citations", "owner")
            _require(
                event == parent.scope["target"]["plan"]["event"]
                and start["header"]["physical_id"] == scope["physical_id"]
                and all(
                    canonical(start[k]) == canonical(scope[k])
                    for k in ("following", "following_publication")
                )
            )
            refs = parent.citations()
            _require(refs is not None)
            start = parent._check(start, "citations")
            checked.append((parent, row, start, refs))

        def snapshot():
            _require(canonical(self._scope()) == canonical(scope))
            history = {}
            for parent, row, start, refs in checked:
                parent._check(start, "citations")
                if not refs:
                    # Confirmed by the owner: nobody from this event can be cited now.
                    continue
                by_proof = {r["ml_evidence_id"]: r for r in refs}

                def permitted():
                    return dict(_move(parent, row, later=True), reuse=[r["author"] for r in refs])

                links = cc.history(self.book, current=permitted)
                _require(
                    links
                    and not history.keys() & links.keys()
                    and {link["contribution"] for link in links.values()} == by_proof.keys()
                )
                for key, item in links.items():
                    r = by_proof[item["contribution"]]
                    body = item["body"]
                    _require(
                        r["author"] == body["author"]
                        and r["event"] == body["event"]
                        and {"researcher": "owner", "reviewer": "advisor"}[r["role"]]
                        == body["role"]
                    )
                    history[key] = item
            return dict(
                **{k: plan[k] for k in ("event", "mac", "registration", "task", "revision")},
                kind="cache-review",
                at=scope["at"],
                roles=scope["roles"],
                denied=scope["denied"],
                history=history,
            )

        with self.book.tx():
            expected = snapshot()
            result = operation(snapshot)
            _require(result is not None and snapshot() == expected)
            return result

    @_hold
    def propose(self):
        """One idempotent local signal with per-role reasons and evidence references."""
        return self._resolve(lambda current: assignment.propose(self.book, current=current))

    @_hold
    def recipients(self, proposal_id):
        """Reopen both ledgers immediately before use. None withholds the entire old selection."""
        return self._resolve(
            lambda current: assignment.recipients(self.book, proposal_id, current=current)
        )
