"""Paired, in-process inputs for the live C4 desk. No grants from the socket.

The paired host registers one offer on the service thread, before the first
proposed frame. desk() rechecks its C4 key, registration and project consent.
Each role supplies its own authenticated live CacheParent context per action.
The host serializes these calls with revocation. Registration is ephemeral:
after restart re-register with resume=True. Only proof IDs survive, never
capabilities, source bodies, paths, answers or completed Tasks.
"""

from copy import deepcopy
from pathlib import Path
from threading import get_ident

from cottage.core import canonical, sha
from .cache_assignment_parent import AssignmentParent
from .cache_live_row import live_row
from .cache_parent import CacheParent, _hold, _require
from .cache_work import CacheWork, Task
from .host_transport import generation


def _digest(value):
    return sha(canonical(value))


def connect(book, receive):
    """Register the paired application's local input pump before service.run.

    Called on the live service thread before each desk drain. No ordinary
    inbox sender can install it. No credentials are persisted on restart.
    """
    _require(callable(receive) and not getattr(book, "cache_host", None))
    book.cache_inputs = receive


class CacheHost:
    def __init__(self, book):
        self.book = book
        self.entries = {}
        self._input_thread = None
        self.receive = getattr(book, "cache_inputs", None)
        book.cache_inputs = None

    @classmethod
    def start(cls, book):
        host = cls(book)
        book.cache_host = host
        CacheWork.attach(book, host.resolve)
        return host

    def poll(self):
        if self.receive is not None and self._input_thread is None:
            self._input_thread = get_ident()
            try:
                self.receive(self)
            except Exception:
                # Failed refresh invalidates live grants, never the C4 offer.
                self.entries.clear()
            finally:
                self._input_thread = None

    @_hold
    def cache_rule(self, action, *, now, current, read=None):
        """Paired local C7 operation. No frame, approval or settings writer."""
        from .cache_trial_host import transact

        _require(self._input_thread == get_ident())
        return transact(self, action, now=now, current=current, read=read)

    @_hold
    def register(
        self,
        *,
        desk,
        owner,
        researcher,
        reviewer,
        program,
        sha256,
        workspace,
        reopen=None,
        completed=None,
        cited=None,
        observer=None,
        now=None,
        following=None,
        resume=False,
    ):
        """Local enrollment only. No read, opinion, close or assignment is submitted here.

        owner(action) supplies the original scope and live owner header. The
        two writer callbacks only answer for their own authenticated session.
        following(), if supplied, returns an AssignmentParent grant with
        exactly one prior ML event. No selection by recency or project name.
        """
        _require(type(resume) is bool and all(callable(x) for x in (owner, researcher, reviewer)))
        key = deepcopy(desk())
        offer = key["proposal"]["offer"]
        _require(self.book.cache_host is self and offer not in self.entries)
        scope = deepcopy(owner("desk")["scope"])
        _require("publication" not in scope)
        entry = _Offer(
            self,
            key,
            desk,
            scope,
            dict(owner=owner, researcher=researcher, reviewer=reviewer),
            dict(program=program, sha256=sha256, workspace=workspace),
            dict(reopen=reopen, completed=completed, cited=cited, observer=observer, now=now),
            following,
        )
        self.entries[offer] = entry
        try:
            task = self.book.cache_work._task(key["proposal"])
            live = task.parent._live("desk", "owner")
            if resume:
                _require("publication" in task.parent.scope)
            else:
                _require(
                    "publication" not in task.parent.scope
                    and live["phase"] == "planning"
                    and live["pending"] is True
                )
        except Exception:
            self.revoke(offer)
            raise
        return entry

    def revoke(self, offer):
        """Drop live inputs now. A later grant cannot use an earlier handle."""
        self.entries.pop(offer, None)

    def resolve(self, offer):
        entry = self.entries.get(offer)
        if entry is not None:
            return entry.task()

    @_hold
    def assignment(self, current):
        grant = current()
        _require(grant["allowed"] is True)
        (event,) = grant["origins"]
        (entry,) = (e for e in self.entries.values() if e.scope["target"]["plan"]["event"] == event)
        origin = entry.parent()
        read = entry.tools["cited"]
        return AssignmentParent(
            self.book,
            current=current,
            origins={event: (origin, lambda: live_row(origin, read=read, later=True))},
        )


class _Offer:
    def __init__(self, host, desk_key, desk, scope, roles, child, tools, following):
        self.host, self.book = host, host.book
        self.key, self.desk = desk_key["proposal"], desk
        self.scope, self.roles, self.child = scope, roles, child
        self.tools, self.following = tools, following
        self.generation = generation(Path(self.book.file).parent)
        self.binding = _digest([self.generation, self.key, scope, child["sha256"]])

    def _check(self):
        _require(
            self.book.cache_host is self.host and self.host.entries.get(self.key["offer"]) is self
        )
        _require(generation(Path(self.book.file).parent) == self.generation)
        _require(
            canonical(self.desk())
            == canonical(
                dict(
                    proposal=self.key,
                    registration=self.scope["registration"],
                    consent=self.scope["consent"],
                )
            )
        )

    def _proofs(self):
        rows = self.book.data(
            "SELECT data FROM store_items WHERE ns='cache.host' AND key=?", self.key["offer"]
        )
        if not rows:
            return {}
        (record,) = rows
        _require(record["binding"] == self.binding)
        return record

    def _remember(self, field, value):
        with self.book.tx():
            self._check()
            record = self._proofs()
            _require(record or field == "publication")
            if field in record:
                _require(canonical(record[field]) == canonical(value))
            else:
                record.update(binding=self.binding)
                record[field] = value
                self.book.q(
                    "INSERT OR REPLACE INTO store_items VALUES('cache.host',?,?)",
                    self.key["offer"],
                    canonical(record),
                )
            self._check()
        return True

    def parent(self):
        self._check()
        scope = deepcopy(self.scope)
        proofs = self._proofs()
        if proofs:
            scope["publication"] = proofs["publication"]

        def current(action, role):
            self._check()
            live = deepcopy(self.roles[role](action))
            _require(canonical(live["scope"]) == canonical(self.scope))
            if proofs:
                # A closed-row lookup makes no AC child call. Require the
                # owner to independently confirm the original mapping now.
                if action == "live_row":
                    _require(canonical(live["publication"]) == canonical(proofs["publication"]))
                live["scope"]["publication"] = proofs["publication"]
            self._check()
            return live

        return CacheParent(self.book, scope, current, **self.child)

    def task(self):
        parent = self.parent()
        record = self._proofs()
        reads = {role: record[role] for role in ("researcher", "reviewer") if role in record}

        def consultation():
            # Recover the value only from the exact committed ML opinion.
            if "reply" in record:
                reply = record["reply"]
                value = parent._pair()["reviewer"]["ml"]["value"]
                if reply["digest"] == _digest(value):
                    return dict(stage="replied", value=value, receipt=reply["receipt"])

        # Following authority may be unavailable until the new AC publication
        # has actually been pinned. This must not block the proposal itself.
        assignment = None
        if self.following and record:
            assignment = self.host.assignment(self.following)

        return Task(
            parent,
            deepcopy(self.key),
            reads=reads,
            save_publication=lambda pin: self._remember("publication", pin),
            consultation=consultation,
            assignment=assignment,
            **self.tools,
        )

    @_hold
    def publication(self):
        """Let the paired owner bind the following grant to its actual saved AC pin."""
        p = self.parent()
        p._live("desk", "owner")
        return p.scope["publication"]

    def _writer(self, role):
        _require(role in ("researcher", "reviewer"))
        p = self.parent()
        s = p._live("desk", role)
        _require("publication" in p.scope and s["phase"] == "planning" and s["pending"] is True)
        return p

    @_hold
    def read(self, role):
        result = self._writer(role).read(role)
        _require(result and self._remember(role, result["receipt"]["id"]))
        return result

    @_hold
    def opinion(self, role, read_id, value):
        _require(self._proofs()[role] == read_id)
        return self._writer(role).opinion(role, read_id, value)

    @_hold
    def consult(self, role, step):
        _require(
            role == {"request": "researcher", "read": "reviewer", "reply": "reviewer"}[step["kind"]]
        )
        reads = {r: self._proofs()[r] for r in ("researcher", "reviewer")}
        response = self._writer(role).consult(reads, step)
        if response and step["kind"] == "reply":
            _require(response["stage"] == "replied" and response["value"] == step["value"])
            receipt = {
                k: response["receipt"][k] for k in ("id", "research_read_id", "review_read_id")
            }
            self._remember("reply", dict(receipt=receipt, digest=_digest(response["value"])))
        return response
