"""Room tasks an app answers through the room-guest relay.

The host shares one task's projected fields with one app account, collects what the relay stored, and checks every
result again against its own ledger. The relay never reaches the host ledger.
"""

import httpx
from cottage.core import require

from lounge import rooms

from . import call_of, reserve, set_call


class Relay:
    def __init__(self, url, host_token, client=None):
        self.url = url.rstrip("/")
        self.http = client or httpx.Client(timeout=5)
        self.headers = {"authorization": f"Bearer {host_token}"}

    def call(self, method, path, body=None):
        r = self.http.request(method, self.url + path, json=body, headers=self.headers)
        if r.status_code >= 400:
            raise ValueError(r.json().get("detail", str(r.status_code)))
        return r.json()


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
    """Shares one task with the app's account. Returns the token the user gives that app, for a short time."""
    t = task(c, assignment_id)
    fields = rooms.project_for(c, t["recipient_id"], assignment_id)
    require(fields is not None, "grant")
    call_id, new = reserve(c, assignment_id, "guest")
    require(call_of(c, call_id)["adapter"] == "guest", "handoff")
    if not new:
        return dict(call=call_of(c, call_id), token=None)
    try:
        relay.call(
            "POST",
            "/host/share",
            dict(
                assignment_id=assignment_id,
                fields=fields,
                **{k: t[k] for k in t if k != "recipient_id"},
            ),
        )
        token = relay.call(
            "POST",
            "/host/principal",
            dict(app=t["app"], account=t["account"], until=t["expires_at"]),
        )
    except (ValueError, httpx.HTTPError) as e:
        # Nothing reached the app; a later share may try again.
        set_call(c, call_id, status="failed", reason=f"relay:{e}")
        raise
    set_call(c, call_id, status="sent", remote_ref=assignment_id)
    return dict(
        call=call_of(c, call_id), token=token["token"], expires_at=token["expires_at"]
    )


def collect(c, relay):
    """Takes what the relay stored into the ledger, checked again here. Returns each verdict."""
    out = []
    got = relay.call("GET", "/host/results")
    for r in got:
        call = rooms.one(
            c, "SELECT id,adapter FROM calls WHERE assignment_id=?", r["assignment_id"]
        )
        t = task(c, r["assignment_id"])
        if call is None or call[1] != "guest" or r["grant_epoch"] != t["grant_epoch"]:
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
        "SELECT id,assignment_id FROM calls WHERE adapter='guest' AND status IN ('sent','waiting')",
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
        "SELECT id,assignment_id FROM calls WHERE adapter='guest' AND status IN ('sent','waiting')",
    ):
        set_call(
            c,
            call_id,
            status="cancelled",
            reason="relay_stopped:read" if aid in read else "relay_stopped",
        )
    return dict(closed=got["closed"], read=sorted(read))
