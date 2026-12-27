"""Local C4/C5 rendezvous. No access grants, decisions or agent submissions on the socket.

The paired host installs CacheWork on its own Core. resolve(offer) returns a live,
independently authenticated task, or None. It must serialize revocation, bind the
registration and project selection to the C4 stamp, and never recover by title.
The desk can ask for a plan or its status, but cannot appoint or speak for a writer.
"""

from dataclasses import dataclass
from uuid import UUID

from cottage.core import canonical
from .cache_assignment_parent import observe_move
from .cache_live_row import live_row
from .cache_parent import _require
from .cache_team_note import explain


@dataclass(frozen=True)
class Task:
    parent: object
    proposal: dict  # offer, selection, index, seq, at, binding from trusted local pin
    reads: dict | None = None
    # Atomic first-publication save. Never replace a saved pin on retry.
    save_publication: object = None
    # Reopen the AC-confirmed close under a fresh closed-phase grant.
    reopen: object = None
    # Nonce-bound completed() and cited() callbacks, not snapshots.
    completed: object = None
    cited: object = None
    observer: object = None
    now: object = None
    assignment: object = None
    consultation: object = None


class CacheWork:
    def __init__(self, book, resolve):
        self.book, self.resolve = book, resolve

    @classmethod
    def attach(cls, book, resolve):
        """Called by the local host with its trusted capability provider, never by a frame."""
        book.cache_work = cls(book, resolve)
        return book.cache_work

    def _task(self, key):
        task = self.resolve(key["offer"])
        _require(task and canonical(key) == canonical(task.proposal))
        p = task.parent
        _require(p.book is self.book and not p.legacy_version_only)
        g = p.scope["closing"]
        _require(
            key["seq"] == g["plan"]["seq"]
            and key["seq"] > 0
            and key["at"] >= 0
            and key["binding"]
            and g["phoneRow"] == {k: key[k] for k in ("offer", "index", "selection")}
        )
        return task

    def lookup(self, action, key):
        """Return no display or binding on any stale or incomplete capability."""
        try:
            _require(action in ("proposed", "closedRow", "team"))
            task = self._task(key)
            p = task.parent
            if action == "proposed" and "publication" not in p.scope:
                pin = p.publication()
                _require(pin and task.save_publication(pin) is True)
                task = self._task(key)
                p = task.parent
                _require(p.scope["publication"] == pin)
            p._target(p.scope["target"], p.scope, "publication")
            live = p._live("desk", "owner")
            if action == "proposed":
                _require(live["phase"] == "planning" and live["pending"] is True)
                return {"ready": True}
            if action == "closedRow":
                # A prepared AC seal without a local commit is not a close.
                # On resume after the ML commit never prepare a second time.
                if live["phase"] == "closing":
                    from . import cache_contribution as cc

                    _require(callable(task.reopen))
                    g = p.scope["closing"]
                    if not cc._rows(self.book, g["plan"], cc.CLOSED, g["execution"]):
                        _require(task.reads and p.commit(task.reads))
                    close = p._committed()
                    _require(task.reopen(close) is True)
                    p = self._task(key).parent
                    _require(p._committed() == close)
                row = p.confirm()
                _require(row and self._task(key).parent.scope == p.scope)
                return {"row": row}
            if live["phase"] == "planning":
                # Only show A's evidence on B when B itself is the pinned successor.
                service = task.assignment
                _require(live["pending"] is True and service and service.book is self.book)
                s = service._scope()
                _require(
                    s["following"] == p.scope["target"]
                    and s["following_publication"] == p.scope["publication"]
                    and s["at"] == key["at"]
                    and len(service.origins) == 1
                )
                origin, current = next(iter(service.origins.values()))
                _require(
                    origin.book is self.book
                    and origin.scope["registration"] == p.scope["registration"]
                    and origin.scope["consent"] == p.scope["consent"]
                )
                selection = service.propose()
                _require(selection)
                recipients = service.recipients(selection["id"])
                _require(recipients is not None)
                if not recipients:
                    # An explicit empty response differs from an unavailable source.
                    note = dict(parts=[], reading=None, owner=None, advisor=None)
                    for role in ("owner", "advisor"):
                        if selection["detail"][role]["reason"] == "no_relevant_experience":
                            note[role] = dict(agent=None, reason="noExperience")
                else:
                    row = current()
                    previous = self.resolve(origin.scope["closing"]["phoneRow"]["offer"])
                    _require(
                        previous
                        and previous.parent.scope == origin.scope
                        and previous.parent.book is self.book
                    )
                    note = explain(
                        origin,
                        row=row,
                        assignment=selection,
                        reads=previous.reads,
                        consultation=previous.consultation() if previous.consultation else None,
                    )
                    _require(note and note["reading"] and row == current())
                    # Never disclose an independent contributor whose citation is withheld.
                    note["parts"] = [
                        part for part in note["parts"] if part["agent"] in recipients.values()
                    ]
                    for part in note["parts"]:
                        if part.get("answered") not in recipients.values():
                            part.pop("answered", None)
                _require(service._scope() == s)
                p._check(live, "desk")
                _require(self._task(key).parent.scope == p.scope)
                return {"note": note}
            _require(live["phase"] == "closed" and live["pending"] is False)
            if task.observer is not None and task.completed and task.now:
                observe_move(
                    p,
                    current=lambda: live_row(p, read=task.completed),
                    observer=task.observer,
                    now=task.now,
                )
            row = live_row(p, read=task.cited, later=True)
            note = explain(
                p,
                row=row,
                reads=task.reads,
                consultation=task.consultation() if task.consultation else None,
            )
            _require(note and note["reading"] and row == live_row(p, read=task.cited, later=True))
            p._check(live, "desk")
            _require(self._task(key).parent.scope == p.scope)
            return {"note": note}
        except Exception:
            return None


def respond(book, frame, generation):
    """A request is a hint only. No authority, program or paths from the wire."""
    body = frame["body"]
    if not generation or body.get("generation") != generation:
        return None
    service = getattr(book, "cache_work", None)
    if not service or service.book is not book:
        return None
    key = body.get("key")
    if not isinstance(key, dict) or set(key) != {
        "offer",
        "selection",
        "index",
        "binding",
        "seq",
        "at",
    }:
        return None
    if any(type(key[k]) is not int for k in ("index", "seq", "at")) or key["index"] != 0:
        return None
    try:
        if str(UUID(key["offer"])) != key["offer"]:
            return None
    except (ValueError, TypeError, AttributeError):
        return None
    result = service.lookup(body.get("action"), key)
    if result:
        return dict(ref=frame["id"], generation=generation, **result)
    return None
