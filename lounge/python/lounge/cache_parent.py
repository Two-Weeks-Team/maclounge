"""Local trusted C5 parent. No app command, source creation or execution.

The host pins an original scope (target, registration, consent, writers and
ML closing grant for one pending selection). current(action, role) must
independently authenticate that original association and the live purpose,
including the pending row for confirm_close and original read rights for
reuse. Supply the current header, phase, AC tick and ML UTC milliseconds.
Only call from the authenticated role's own operation. Never build grants
from a phone message or take a phase, selection or permission from stdin.
For a real plan pin scope["publication"] = {evidence_id, version} from the
verified AC mapping at planning, alongside target.source = version. Revalidate
the mapping in current(). For citations supply following_publication with the
independently bound following plan. Never reconstruct pins by looking up the
latest matching version. Only explicitly legacy callers may use version alone.
None means hold, including when a child or database may have committed.
"""

from copy import deepcopy
from functools import wraps
from hashlib import sha256 as file_digest
from pathlib import Path
from tempfile import TemporaryDirectory

from cottage.core import canonical, sha
from . import cache_contribution as cc, team_bridge
from .cache_move_bridge import committed_row


def _require(valid):
    if not valid:
        raise ValueError("unconfirmed C5 scope")


def _hold(fn):
    @wraps(fn)
    def guarded(self, *args, **kwargs):
        try:
            _require(not self.book.depth)
            return fn(self, *args, **kwargs)
        except Exception:
            # Both Core backends and the trusted provider can fail. No fallback
            # to generic close or execution, and no private details in errors.
            return None

    return guarded


def _digest(session):
    return list(bytes.fromhex(sha(session)))


class CacheParent:
    def __init__(
        self,
        book,
        scope,
        current,
        *,
        program,
        sha256,
        workspace,
        legacy_version_only=False,
    ):
        self.legacy_version_only = legacy_version_only is True
        self.book, self.scope, self.current = book, deepcopy(scope), current
        self.program, self.digest, self.workspace = (
            Path(program),
            sha256,
            Path(workspace),
        )

    def _live(self, action, role):
        s = deepcopy(self.current(action, role))
        _require(s["allowed"] is True and canonical(s["scope"]) == canonical(self.scope))
        h, g = s["header"], self.scope["closing"]
        r, c = self.scope["registration"], self.scope["consent"]
        p = self.scope["target"]["plan"]
        _require(cc._binding(g) and "phoneRow" in g and g["plan"] == p)
        _require(
            h["protocol"] == "team.parent.c5.v1"
            and h["paired"] is True
            and h["role_id"] == role
            and h["physical_id"] == r["physical_id"]
            and h["machine"] == h["device_id"] == r["device"] == p["mac"]
            and r["id"] == c["registration_id"]
            and r["generation"] == c["registration_generation"]
            and p["registration"]
            == f"{r['id']}.{r['generation']}.{c['generation']}.{c['window']['from']}"
        )
        _require(self.book.q("SELECT 1 FROM events WHERE id=?", p["event"]))
        now = s["now"]
        _require(
            type(now) is int
            and now < h["valid_until"]
            and type(s["now_ms"]) is int
            and s["now_ms"] >= 0
        )
        for item in (r, c):
            _require(item["window"]["from"] <= now < item["window"]["until"])
        if action in ("prepare_close", "confirm_close"):
            _require(s["pending"] is True)
        if action == "prepare_close":
            for writer in self.scope["writers"].values():
                _require(writer["window"]["from"] <= now < writer["window"]["until"])
        if role == "owner":
            _require(h["actor_id"] == r["owner"])
        else:
            w = self.scope["writers"][role]
            _require(
                w["role"] == role
                and w["session_id"] == h["session_id"]
                and w["actor_id"] == h["actor_id"]
                and w["window"]["from"] <= now < w["window"]["until"]
            )
        return s

    def _check(self, prior, action, role="owner"):
        live = self._live(action, role)
        for key in ("now", "now_ms"):
            _require(live[key] >= prior[key])
        _require(canonical(dict(prior, now=live["now"], now_ms=live["now_ms"])) == canonical(live))
        return live

    def _target(self, target, provider, key):
        plan, version = target["plan"], target["source"]
        original = self.scope["target"]["plan"]
        _require(
            cc._plan(plan)
            and plan["mac"] == original["mac"]
            and plan["registration"] == original["registration"]
        )
        if self.legacy_version_only:
            _require(key not in provider and set(version) == {"revision", "digest"})
            return target

        pin = provider[key]
        ident = pin["evidence_id"]
        _require(
            type(ident) is int
            and 0 < ident < 2**63
            and canonical(pin["version"]) == canonical(version)
            and set(version) == {"revision", "digest"}
            and type(version["revision"]) is int
            and 0 < version["revision"] < 2**63
            and isinstance(version["digest"], list)
            and len(version["digest"]) == 32
            and all(type(b) is int and 0 <= b <= 255 for b in version["digest"])
        )
        # The private bridge accepts exactly one source variant. No retry as Version.
        return dict(target, source={"evidence_id": ident})

    def _send(self, s, action, role, **payload):
        marker = dict(protocol="cottage.cache-candidate.v1", action=action)
        binary = self.program.read_bytes()
        _require(file_digest(binary).hexdigest() == self.digest)
        with TemporaryDirectory() as scratch:
            pinned = Path(scratch) / "bridge"
            pinned.write_bytes(binary)
            pinned.chmod(0o500)
            live = self._check(s, action, role)
            header = live["header"]
            target = self.scope["target"]
            if action == "source":
                origin = {k: target[k] for k in ("plan", "project")}
            else:
                origin = self._target(target, self.scope, "publication")
            if action == "citations":
                payload["origin"] = origin
                payload["next"] = self._target(live["following"], live, "following_publication")
            else:
                payload["target"] = origin
            context = dict(
                registration=self.scope["registration"],
                consent=self.scope["consent"],
                phase=live["phase"],
            )
            frame = dict(
                session_id=header["session_id"],
                sequence=1,
                expected=marker,
                now=live["now"],
                context=context,
                call=dict(action=action, **payload),
            )
            reply = team_bridge.exchange(
                pinned,
                self.workspace,
                team_bridge.line(header) + team_bridge.line(frame),
                team_bridge.line(marker),
            )
        _require(reply["status"] == "ok")
        self._check(live, action, role)
        return reply

    def _read_id(self, role, receipt):
        t, w = self.scope["target"], self.scope["writers"][role]
        _require(
            receipt["plan"] == t["plan"]
            and receipt["role"] == role
            and receipt["author"] == w["actor_id"]
            and receipt["session_digest"] == _digest(w["session_id"])
            and receipt["source_revision"] == t["source"]["revision"]
            and receipt["source_digest"] == t["source"]["digest"]
        )
        if not self.legacy_version_only:
            _require(
                type(receipt["evidence_id"]) is int
                and receipt["evidence_id"] == self.scope["publication"]["evidence_id"]
            )
        return receipt["id"]

    @_hold
    def publication(self):
        """Planning only. Pin once with the proposal. Never use this to recover a missing pin."""
        s = self._live("source", "owner")
        _require(not self.legacy_version_only and "publication" not in self.scope)
        _require(s["phase"] == "planning" and s["pending"] is True)
        pin = self._send(s, "source", "owner")["publication"]
        self._target(self.scope["target"], {"publication": pin}, "publication")
        return pin

    @_hold
    def read(self, role):
        live = self._live("read", role)
        reply = self._send(live, "read", role, writer=self.scope["writers"][role])
        self._read_id(role, reply["receipt"])
        return reply

    @_hold
    def opinion(self, role, read_id, value):
        s = self._live("opinion", role)
        w, t = self.scope["writers"][role], self.scope["target"]
        g, p = s["grant"], t["plan"]
        _require(
            g["allowed"] is True
            and g["plan"] == p
            and g["seenBasis"] == p["basis"]
            and g["actor"] == w["actor_id"]
            and g["role"] == role
            and g["session"] == w["session_id"]
            and g["phase"] == s["phase"] == "planning"
        )
        result = self._send(s, "opinion", role, writer=w, read_id=read_id, value=value)["opinion"]
        _require(self._read_id(role, result["read"]) == read_id and result["value"] == value)

        def recheck():
            return self._check(s, "opinion", role)

        with self.book.tx():
            mark = cc.contribute(
                self.book,
                p,
                result["value"],
                current=lambda: recheck()["grant"],
                now=lambda: recheck()["now_ms"],
            )
            _require(mark and cc._proofs(self.book, p, [mark]) == mark["evidence_ids"])
            recheck()
        return mark["evidence_ids"][0]

    @_hold
    def consult(self, reads, step):
        """Explicit request/read/reply only. Never write a consultation as an independent vote."""
        role = {"request": "researcher", "read": "reviewer", "reply": "reviewer"}[step["kind"]]
        live = self._live("consult", role)
        _require(live["permission"])
        w = self.scope["writers"]
        fields = dict(
            researcher=w["researcher"],
            reviewer=w["reviewer"],
            research_read_id=reads["researcher"],
            review_read_id=reads["reviewer"],
            permission=live["permission"],
            step=step,
        )
        result = self._send(live, "consult", role, input=fields)["consultation"]
        receipt = result["receipt"]
        _require(
            receipt["research_read_id"] == reads["researcher"]
            and receipt["review_read_id"] == reads["reviewer"]
        )
        return result

    def _pair(self):
        p = self.scope["target"]["plan"]
        rows = cc._rows(self.book, p)
        _require(len(rows) == 2 and cc._proofs(self.book, p, rows))
        pair = {}
        for role, local in (("researcher", "owner"), ("reviewer", "advisor")):
            w = self.scope["writers"][role]
            (mark,) = (row for row in rows if row["detail"]["role"] == local)
            b = mark["detail"]
            _require(b["author"] == w["actor_id"] and b["session"] == sha(w["session_id"]))
            value = {k: b[k] for k in ("forecastBytes", "vote", "reason", "prediction") if k in b}
            _require(cc._value(local, value))
            ml = dict(
                evidence_id=mark["evidence_ids"][0],
                plan=p,
                author=b["author"],
                role=local,
                seen_basis=b["seenBasis"],
                session_digest=list(bytes.fromhex(b["session"])),
                value=value,
                at_ms=b["at"],
            )
            pair[role] = dict(writer=w, ml=ml)
        return pair

    def _binding(self):
        g = self.scope["closing"]
        return dict(
            execution=g["execution"],
            executor=g["actor"],
            session_digest=_digest(g["session"]),
            phone_row=cc._binding(g)["phoneRow"],
        )

    @_hold
    def commit(self, reads):
        """Seal AC first. Return only the ML transaction ID, never a row to consume."""
        s = self._live("prepare_close", "owner")
        # Never retroactively seal an ML close. Resume it via confirm only.
        g = self.scope["closing"]

        def open_pair():
            _require(not cc._rows(self.book, g["plan"], cc.CLOSED, g["execution"]))
            return [dict(entry, read_id=reads[role]) for role, entry in self._pair().items()]

        picks = open_pair()
        self._send(
            s,
            "prepare_close",
            "owner",
            binding=self._binding(),
            picks=picks,
        )

        def recheck():
            return self._check(s, "prepare_close")

        with self.book.tx():
            _require(picks == open_pair())
            key = cc.close_plan(
                self.book,
                current=lambda: recheck()["scope"]["closing"],
                now=lambda: recheck()["now_ms"],
            )
            _require(key and self._committed()["id"] == key)
            recheck()
        return key

    def _committed(self):
        g = self.scope["closing"]
        p = g["plan"]
        (mark,) = cc._rows(self.book, p, cc.CLOSED, g["execution"])
        ids = sorted(entry["ml"]["evidence_id"] for entry in self._pair().values())
        _require(ids and len(ids) == 2 and cc._same(mark, p, cc._binding(g), g["execution"], ids))
        return dict(
            id=mark["id"],
            plan=p,
            evidence_ids=ids,
            binding=self._binding(),
            closed_at_ms=mark["detail"]["closedAt"],
        )

    @_hold
    def confirm(self):
        """Reopen after commit or lost reply. Only this result feeds closedRow."""
        s = self._live("confirm_close", "owner")

        def pending():
            return committed_row(
                self.book,
                current=lambda: self._check(s, "confirm_close")["scope"]["closing"],
            )

        row = pending()
        close = self._committed()
        _require(row and row["closeID"] == close["id"])
        self._send(s, "confirm_close", "owner", close=close)
        _require(row == pending())
        return row

    @_hold
    def citations(self):
        """Currently permitted references only. Require separate cc.history for observed experience.

        [] is the owner's explicit answer that nobody is citable now; None holds.
        """
        s = self._live("citations", "owner")
        close = self._committed()
        following = s["following"]
        _require(self.book.q("SELECT 1 FROM events WHERE id=?", following["plan"]["event"]))
        refs = self._send(
            s,
            "citations",
            "owner",
            close=close,
            reusable_authors=s["authors"],
        )["citations"]
        p = close["plan"]
        pair = self._pair()
        _require(isinstance(refs, list) and len({r["ml_evidence_id"] for r in refs}) == len(refs))
        for r in refs:
            ml = pair[r["role"]]["ml"]
            _require(
                r["close_id"] == close["id"]
                and r["event"] == p["event"]
                and r["mac"] == p["mac"]
                and r["revision"] == p["revision"]
                and r["ml_evidence_id"] in close["evidence_ids"]
                and r["author"] in s["authors"]
                and r["author"] == ml["author"]
                and r["ml_evidence_id"] == ml["evidence_id"]
            )
        _require(close == self._committed())
        self._check(s, "citations")
        return refs
