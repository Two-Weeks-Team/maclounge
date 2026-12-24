"""An opt-in team.v1 adapter. The paired Mac supplies authority, never stdin."""

import hashlib
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

from cottage.core import canonical


def line(value):
    raw = canonical(value).encode() + b"\n"
    if len(raw) > 8192:
        raise ValueError("team frame too large")
    return raw


# Map the inherited read end in the child only. No preexec_fn in a threaded
# host, no shell, no request or proof in argv or the environment.
_LAUNCH = """
import os, sys
fd = int(sys.argv[1])
os.dup2(fd, 3)
if fd != 3:
    os.close(fd)
os.execv(sys.argv[2], [sys.argv[2], "bridge", "--stdio"])
"""


def exchange(program, workspace, control, request):
    reader, writer = os.pipe()
    with os.fdopen(reader, "rb"), os.fdopen(writer, "wb", buffering=0) as pipe:
        # Fail closed before sending stdin if the private pipe cannot fit both lines.
        os.set_blocking(writer, False)
        if pipe.write(control) != len(control):
            raise OSError("incomplete parent frame")
        pipe.close()
        with subprocess.Popen(
            [sys.executable, "-I", "-S", "-c", _LAUNCH, str(reader), program],
            cwd=workspace,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            pass_fds=(reader,),
            env={},
        ) as child:
            try:
                raw, _ = child.communicate(request, timeout=5)
            except subprocess.TimeoutExpired:
                child.kill()
                child.communicate()
                raise
            if (
                child.returncode
                or len(raw) > 8192
                or raw.count(b"\n") != 1
                or not raw.endswith(b"\n")
            ):
                raise ValueError("missing team reply")
            return json.loads(raw)


def checked_reply(reply, envelope):
    status = reply["status"]
    if type(reply["replay"]) is not bool or status not in {
        "inspected",
        "awaiting_decision",
        "pending_undo",
        "cancelled",
        "denied",
        "held",
        "unknown",
        "verifying",
        "verified",
    }:
        raise ValueError("invalid team reply")
    start, effect = reply.get("start"), reply.get("effect")
    if status in {"verifying", "unknown", "verified"}:
        if (
            start["execution_id"] != "team:" + envelope["operation_id"]
            or type(start["started_at"]) is not int
        ):
            raise ValueError("unrelated start")
    elif start is not None:
        raise ValueError("unexpected start")
    if status == "verified":
        if (
            effect["execution_id"] != start["execution_id"]
            or not isinstance(effect["observer"], str)
            or not effect["observer"]
            or effect["observer"] == envelope["actor_id"]
            or type(effect["observed_at"]) is not int
            or effect["observed_at"] < start["started_at"]
        ):
            raise ValueError("missing independent readback")
    elif effect is not None:
        raise ValueError("unexpected effect")
    return reply


def readback(reply, envelope):
    """The independent readback of a verified team.v1 reply, or None.

    Only checked_reply decides: a reply that is not verified, names another
    start or has no observer other than the actor counts as no readback."""
    try:
        reply = checked_reply(reply, envelope)
    except (KeyError, TypeError, ValueError):
        return None
    return dict(reply["effect"]) if reply["status"] == "verified" else None


class TeamBridge:
    """One private child per request in a pre-enrolled AC04 fixture directory.

    The trusted parent callback supplies the current session and the independently
    reviewed frame, including clock, expected envelope and any confirmation.
    Never construct either from the incoming event. Only the child opens its DB.
    """

    def __init__(self, program, sha256, workspace, parent):
        self.program = Path(program).absolute()
        self.sha256 = sha256
        self.workspace = Path(workspace).absolute()
        self.parent = parent

    def request(self, envelope):
        # A failed lookup says nothing about a previous start, even when
        # validation fails before the child can be launched.
        uncertain = isinstance(envelope, dict) and envelope.get("action") == "status"

        def failure(reason):
            if uncertain:
                return {"status": "unknown", "reason": "readback_required"}
            return {"status": "held", "reason": reason}

        try:
            if not isinstance(envelope, dict) or envelope.get("schema") != "team.v1":
                return failure("version")
            request = line(envelope)
            # Execute exactly the bytes we measured even if the installed CLI changes.
            binary = self.program.read_bytes()
            if hashlib.sha256(binary).hexdigest() != self.sha256:
                return failure("version")
            with tempfile.TemporaryDirectory() as scratch:
                pinned = Path(scratch) / "bridge"
                pinned.write_bytes(binary)
                pinned.chmod(0o500)
                header, frame = self.parent()
                if (
                    header["protocol"] != "team.parent.v1"
                    or header["paired"] is not True
                    or header["session_id"] != frame["session_id"]
                    or frame["sequence"] != 1
                    or line(frame["expected"]) != request
                ):
                    return failure("review_changed")
                control = line(header) + line(frame)
                uncertain = uncertain or "confirmation" in frame
                result = exchange(pinned, self.workspace, control, request)
                return checked_reply(result, envelope)
        except (OSError, KeyError, TypeError, ValueError, subprocess.SubprocessError):
            return failure("connection")


def _unique_fields(pairs):
    fields = dict(pairs)
    if len(fields) != len(pairs):
        raise ValueError("duplicate handoff field")
    return fields


def handoff_preview(raw, *, terms, viewer, generation, now, current, state):
    """Project an authenticated Rust export for local Swift display only.

    Supply bound terms, viewer, session generation and fresh ledger readings.
    Swift TeamHandoff performs the final contract and state checks. Reject
    duplicate fields here because a dictionary would erase the ambiguity.
    No stdin action, shared database, bearer token or execution fallback.
    """
    try:
        if (
            viewer != terms["recipient"]
            or not all(
                isinstance(v, str) and v.strip()
                for v in (viewer, generation, terms["offer"])
            )
            or state not in ("offered", "accepted")
            or not all(type(v) is int for v in (terms["from"], now, terms["until"]))
            or not terms["from"] <= now < terms["until"]
            or hashlib.sha256(raw).hexdigest() != terms["packet_digest"]
        ):
            return None
        packet = json.loads(raw, object_pairs_hook=_unique_fields)
        if (
            packet["case_id"] != terms["case_id"]
            or packet["epoch"] != terms["epoch"]
            or not packet["refs"]
            or any(now >= ref["expires_at"] for ref in packet["refs"])
        ):
            return None
        execution = packet["execution_id"]
        if packet.keys() != {
            "case_id",
            "epoch",
            "goal",
            "refs",
            "restrictions",
            "open_items",
            "execution_id",
        } or any(
            ref.keys() != {"case_id", "source_id", "revision", "digest", "expires_at"}
            for ref in packet["refs"]
        ):
            return None
        if not isinstance(current, list) or len(current) != int(execution is not None):
            return None
        if current and current[0]["id"] != execution:
            return None
        return {
            "packet": packet,
            "offer": terms["offer"],
            "recipient": viewer,
            "viewer": viewer,
            "session": generation,
            "validFrom": terms["from"],
            "validUntil": terms["until"],
            "state": state,
            "current": [
                {k: row[k] for k in ("id", "target", "cost")} for row in current
            ],
            "now": now,
        }
    except (AttributeError, KeyError, TypeError, ValueError):
        return None


def practice_checklist(raw, *, profile, role, capabilities):
    """Preview the bundled AC05 exercise. This cannot install a skill or grant access."""
    if (
        profile != "A"
        or role != "reviewer"
        or not isinstance(capabilities, (set, frozenset))
        or "import_skill" not in capabilities
        or not isinstance(raw, bytes)
        or hashlib.sha256(raw).hexdigest()
        != "2d80a6f88042a01bafe1346f210160fc9f701d78cda93e859ffe29b713711a72"
    ):
        return None
    return json.loads(raw)
