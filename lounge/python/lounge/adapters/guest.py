"""Room tasks an app answers through the room-guest relay.

The host shares one task's projected fields with one app account, collects what the relay stored, and checks every
result again against its own ledger. The relay never reaches the host ledger.
"""

import httpx
from cottage.core import require

from lounge import rooms

from . import call_of, reserve, set_call


LOCAL = ("127.0.0.1", "localhost", "::1")


def local_only(url):
    """Only a relay or recipient on this machine, until a real one is chosen and paid for. The host is parsed, so a
    user part like http://127.0.0.1:1@elsewhere does not pass."""
    u = httpx.URL(url)
    require(u.scheme == "http" and u.host in LOCAL and not u.userinfo, "local")
    return str(u).rstrip("/")


class Relay:
    def __init__(self, url, host_token, client=None):
        self.url = local_only(url)
        self.http = client or httpx.Client(timeout=5)
        self.headers = {"authorization": f"Bearer {host_token}"}

    def call(self, method, path, body=None):
        r = self.http.request(method, self.url + path, json=body, headers=self.headers)
        if r.status_code >= 400:
            raise ValueError(r.json().get("detail", str(r.status_code)))
        return r.json()


# A share that is not settled: reserved before the call (the host may have stopped right after the relay stored it),
# unknown after a lost answer, failed when the relay refused. Each is looked up before anything is sent again.
OPEN_UNSURE = ("reserved", "unknown", "failed")
# Every share the relay may still hold, closed when the ledger stops allowing it or the relay stops.
OPEN = ("reserved", "sent", "waiting", "unknown")


def task(c, assignment_id):
    row = rooms.one(
        c,
        "SELECT a.room_id,a.revision,a.grant_epoch,a.purpose,a.expires_at,a.recipient_id,i.app,i.account"
        " FROM assignments a JOIN identities i ON i.id=a.recipient_id WHERE a.id=?",
        assignment_id,
    )
    require(row is not None, "assignment")
    keys = [
        "room_id",
        "revision",
        "grant_epoch",
        "purpose",
        "expires_at",
        "recipient_id",
        "app",
        "account",
    ]
    return dict(zip(keys, row))


def share(c, assignment_id, relay):
    """Shares one task with the app's account. Returns the token the user gives that app, for a short time.

    A share whose answer was lost may still be on the relay. It is marked unknown, closed like any open share when
    the ledger stops allowing it, and on a retry looked up instead of sent again.
    """
    t = task(c, assignment_id)
    fields = rooms.project_for(c, t["recipient_id"], assignment_id)
    require(fields is not None, "grant")
    call_id, new = reserve(c, assignment_id, "guest")
    call = call_of(c, call_id)
    require(call["adapter"] == "guest", "handoff")
    if not new and call["status"] not in OPEN_UNSURE:
        return dict(call=call, token=None)
    try:
        held = None if new else relay.call("GET", f"/host/assignments/{assignment_id}")
        if held is None or held.get("status") == "absent":
            relay.call(
                "POST",
                "/host/share",
                dict(
                    assignment_id=assignment_id,
                    fields=fields,
                    **{k: t[k] for k in t if k != "recipient_id"},
                ),
            )
        # A retry cannot know whether the token of the lost attempt reached anyone, so it asks for a fresh one. The
        # relay ends the old one; the user gives the new one to the app.
        token = relay.call(
            "POST",
            "/host/principal",
            dict(
                app=t["app"],
                account=t["account"],
                until=t["expires_at"],
                rotate=not new,
            ),
        )
    except ValueError as e:
        # The relay answered and refused: nothing of this task is on it.
        set_call(c, call_id, status="failed", reason=f"relay:{e}")
        raise
    except httpx.HTTPError as e:
        set_call(c, call_id, status="unknown", reason=f"relay:{type(e).__name__}")
        raise
    set_call(c, call_id, status="sent", remote_ref=assignment_id, reason="")
    return dict(
        call=call_of(c, call_id),
        token=token["token"],
        expires_at=token["expires_at"],
        replaced_earlier_token=bool(token.get("rotated")),
    )


def collect(c, relay):
    """Takes what the relay stored into the ledger, checked again here. Returns each verdict."""
    out = []
    got = relay.call("GET", "/host/results")
    for r in got:
        call = rooms.one(
            c, "SELECT id,adapter FROM calls WHERE assignment_id=?", r["assignment_id"]
        )
        try:
            t = task(c, r["assignment_id"])
        except ValueError:
            # A task this ledger does not know: refuse it and acknowledge it, so later results still come in.
            t = None
        if (
            t is None
            or call is None
            or call[1] != "guest"
            or r["grant_epoch"] != t["grant_epoch"]
        ):
            verdict = "refused:mismatch"
        else:
            try:
                verdict = rooms.post_result(
                    c,
                    r["assignment_id"],
                    "guest:" + r["result_id"],
                    t["recipient_id"],
                    r["revision"],
                    r["answer"],
                    room_id=t["room_id"],
                )
            except ValueError as e:
                verdict = f"refused:{e}"
        if call is not None:
            status = "answered" if not verdict.startswith("refused") else "failed"
            set_call(c, call[0], status=status, reason=verdict)
        out.append(dict(assignment_id=r["assignment_id"], verdict=verdict))
    if got:
        relay.call("POST", "/host/results/ack", dict(seqs=[r["seq"] for r in got]))
    return out


def sync(c, relay):
    """Closes on the relay every shared task the ledger no longer allows: revoked, expired, withdrawn or stale."""
    out = []
    for call_id, aid in rooms.one_all(
        c,
        "SELECT id,assignment_id FROM calls WHERE adapter='guest' AND status IN (?,?,?,?)",
        *OPEN,
    ):
        t = task(c, aid)
        if rooms.project_for(c, t["recipient_id"], aid) is None:
            read = relay.call("POST", "/host/revoke", dict(assignment_id=aid))["read"]
            set_call(
                c,
                call_id,
                status="cancelled",
                reason="revoked:read" if read else "revoked:unread",
            )
            out.append(dict(assignment_id=aid, read=read))
    return out


def disconnect(c, relay):
    """Stops the relay. Open tasks close; what the apps already read is reported, since it cannot be taken back."""
    got = relay.call("POST", "/host/disconnect")
    read = set(got["read"])
    for call_id, aid in rooms.one_all(
        c,
        "SELECT id,assignment_id FROM calls WHERE adapter='guest' AND status IN (?,?,?,?)",
        *OPEN,
    ):
        set_call(
            c,
            call_id,
            status="cancelled",
            reason="relay_stopped:read" if aid in read else "relay_stopped",
        )
    return dict(closed=got["closed"], read=sorted(read))
