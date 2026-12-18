import hashlib
import os

from cottage.core import canonical, stamp


class Unknown(Exception):
    """The effect may exist. Nothing may run it again until someone checks."""


def sync(path):
    fd = os.open(path, os.O_RDONLY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def publish(c, receipt, folder, name, data):
    """Write data once under name. The plan is stored before any byte reaches the disk.

    The final name appears only through a hard link from a private temporary file, so an existing file
    is never replaced and a crash leaves either nothing or the whole file.
    """
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    expected = hashlib.sha256(data).hexdigest()
    plan = dict(path=str(folder.relative_to(c.home) / name), sha256=expected)
    c.q(
        "UPDATE receipts SET data=json_set(data,'$.plan',json(?)) WHERE id=? AND json_extract(data,'$.state')='executing'",
        canonical(plan),
        receipt["id"],
    )
    tmp = folder / f".{name}.{receipt['id']}.tmp"
    with os.fdopen(
        os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "wb"
    ) as f:
        f.write(data)
        f.flush()
        os.fsync(f.fileno())
    final = folder / name
    try:
        os.link(tmp, final)
    except FileExistsError:
        raise Unknown("another file holds this name") from None
    finally:
        tmp.unlink(missing_ok=True)
    sync(folder)
    if hashlib.sha256(final.read_bytes()).hexdigest() != expected:
        raise Unknown("published bytes differ")
    return plan


def lookup(c, key):
    """Check a run that stopped while executing. dict: done, None: surely not published, Unknown: unsure."""
    (r,) = c.data(
        "SELECT data FROM receipts WHERE json_extract(data,'$.idempotency_key')=? AND json_extract(data,'$.state')='executing'",
        key,
    )
    plan = r.get("plan")
    if not plan:
        return None  # The plan is stored before any write, so nothing was written.
    final = c.home / plan["path"]
    for tmp in final.parent.glob(f".{final.name}.{r['id']}.tmp"):
        tmp.unlink()  # Never published. Safe to drop.
    if not final.exists():
        return None
    if hashlib.sha256(final.read_bytes()).hexdigest() != plan["sha256"]:
        raise Unknown("published bytes differ")
    return dict(plan, recovered=True)


def mock(c, req, receipt):
    name = receipt["idempotency_key"] + ".json"
    plan = publish(c, receipt, c.home / "mock", name, canonical(req).encode())
    return dict(mock=True, file=name, **plan)


def routed(c, key, other):
    """The lookup for a stopped run: storage runs are settled by looking at the files, the rest by `other`."""
    from . import storage_actions

    tool = c.q(
        "SELECT json_extract(a.data,'$.tool') FROM receipts x JOIN approval_requests a ON a.id=x.request_id"
        " WHERE json_extract(x.data,'$.idempotency_key')=?",
        key,
    )
    if tool and tool[0][0] == "storage_action":
        return storage_actions.lookup(c, key)
    return other(c, key)


def flow_stopped(c, req):
    """Whether the flow run that proposed this request failed: a step of the run ended in an error, or resuming it
    after the decision failed. A run whose flow has not been resumed yet is not this."""
    v = c.get("verdicts", req["verdict_id"])
    failed = v.get("run_id") and c.q(
        "SELECT 1 FROM node_runs WHERE event=? AND json_extract(data,'$.run_id')=? AND json_extract(data,'$.outcome')='error' LIMIT 1",
        v["event_id"],
        v["run_id"],
    )
    stopped = c.q(
        "SELECT 1 FROM signals WHERE json_extract(data,'$.kind')='resume_failed' AND json_extract(data,'$.ref_id')=? LIMIT 1",
        req["id"],
    )
    return bool(failed or stopped)


def tick(c, now=None, execute=mock):
    from .phone_confirm import gate

    now = now or stamp()
    # A run approved on the phone waits here for the phone's confirmation; claim_executable never takes it before.
    gate(c, now)
    closed = []
    from .runner import unsupported

    for req, r in c.claim_executable(now):
        if flow_stopped(c, req):
            # The flow that asked for this run failed after the approval (in this release or an earlier one): the run
            # waited on a step that never accepted it, so it does not start now.
            closed.append(c.finish(r["id"], False, dict(error="flow_stopped")))
            c.enqueue_bridge(
                "card",
                dict(
                    id=r["id"],
                    receipt_id=r["id"],
                    title="Approved action stopped",
                    question="The workflow stopped after approval. Approve again to retry.",
                ),
                c.get("verdicts", req["verdict_id"])["event_id"],
            )
            continue
        why = unsupported(c, req)
        if why:
            # Checked again right before the effect: nothing runs that its evidence no longer carries.
            closed.append(
                c.finish(r["id"], False, dict(error="unsupported", reason=why))
            )
            continue
        from . import storage_actions

        try:
            # Storage actions never go to a mail or calendar sink: they run here, on the Mac's own files.
            result = (
                storage_actions.execute if req["tool"] == "storage_action" else execute
            )(c, req, r)
        except storage_actions.Refused as exc:
            closed.append(
                c.finish(r["id"], False, dict(error="refused", reason=str(exc)))
            )
        except Unknown as exc:
            closed.append(
                c.transition(r["id"], "executing", "unknown", dict(error=str(exc)))
            )
        except Exception as exc:
            closed.append(c.finish(r["id"], False, dict(error=type(exc).__name__)))
        else:
            closed.append(c.finish(r["id"], True, result))
        if req["tool"] == "storage_action":
            storage_actions.publish(c)
    return closed


def mock_smtp(c, req, receipt):
    """File-only test sink. Append on every delivery so duplicates remain observable."""
    from email.message import EmailMessage

    key = receipt["idempotency_key"]
    folder = c.home / "outbox"
    folder.mkdir(mode=0o700, exist_ok=True)
    msg = EmailMessage()
    msg["To"] = req["args"]["to"]
    msg["Subject"] = req["args"]["subject"]
    msg.set_content(req["args"]["body"])
    with (folder / (key + ".eml")).open("wb") as f:
        f.write(msg.as_bytes())
    with (folder.parent / "smtp.jsonl").open("a") as f:
        f.write(canonical(key) + "\n")
    return dict(mock=True, key=key)


def mock_lookup(c, key):
    path = c.home / "smtp.jsonl"
    if path.exists() and canonical(key) in path.read_text().splitlines():
        return dict(mock=True, key=key)


def local_files(c, req, receipt):
    """Stage a user-reviewed file locally. No send or calendar API."""
    from datetime import datetime
    from email.message import EmailMessage

    from icalendar import Calendar, Event

    args = req["args"]
    key = receipt["idempotency_key"]
    folder = c.home / "outbox"
    folder.mkdir(mode=0o700, exist_ok=True)
    if req["tool"] == "send_email":
        obj = EmailMessage()
        obj["To"] = args["to"]
        obj["Subject"] = args["subject"]
        obj.set_content(args["body"])
        data = obj.as_bytes()
        suffix = ".eml"
    elif req["tool"] == "create_event":
        obj = Calendar()
        obj.add("prodid", "-//Lounge//KO")
        obj.add("version", "2.0")
        event = Event()
        event.add("uid", key)
        event.add("summary", args["title"])
        event.add("description", args["description"])
        for field in ("start", "end"):
            event.add("dt" + field, datetime.fromisoformat(args[field]))
        obj.add_component(event)
        data = obj.to_ical()
        suffix = ".ics"
    else:
        raise PermissionError("disabled connector")
    plan = publish(c, receipt, folder, key + suffix, data)
    return dict(file=key + suffix, local_only=True, **plan)


def recipient(url, timeout=1.0):
    """Delivers approved mail and events to a recipient over HTTP, keyed by the run's idempotency key.

    Returns (execute, lookup). A response that never comes is checked by lookup only; nothing is sent again. The plan
    is stored before the request leaves, so a stopped run is looked up on recovery instead of being guessed.
    """
    import httpx

    url = url.rstrip("/")
    http = httpx.Client(timeout=timeout)
    paths = dict(send_email="mail", create_event="events")

    def lookup(c, key, want=None):
        """What the recipient holds under this key: a dict when it shows the delivery planned, None when it says it has
        none, and Unknown when its answer cannot settle it."""
        if want is None:
            rows = c.data(
                "SELECT data FROM receipts WHERE json_extract(data,'$.idempotency_key')=?",
                key,
            )
            plan = rows[0].get("plan") if rows else None
            if not plan:
                return None  # The plan is stored before the request leaves, so nothing left.
            if plan.get("recipient") != url:
                # The run went to another recipient. Its key is not shown here, and this one cannot settle it.
                raise Unknown("the run was planned for another recipient")
            want = plan["kind"]
        r = http.get(f"{url}/deliveries/{key}")
        if r.status_code == 404:
            return None
        r.raise_for_status()
        try:
            got = r.json()
            kind, id = got["kind"], got["id"]
        except (ValueError, KeyError, TypeError):
            raise Unknown("the recipient's record could not be read") from None
        if kind != want or not isinstance(id, str) or not id:
            raise Unknown("the recipient's record does not match the delivery")
        return dict(delivered=kind, id=id, recovered=True)

    def execute(c, req, receipt):
        kind = paths.get(req["tool"])
        if kind is None:
            raise PermissionError("disabled connector")
        key = receipt["idempotency_key"]
        plan = dict(recipient=url, kind=kind)
        c.q(
            "UPDATE receipts SET data=json_set(data,'$.plan',json(?)) WHERE id=? AND json_extract(data,'$.state')='executing'",
            canonical(plan),
            receipt["id"],
        )

        def ask(why, refused=False):
            # It may have arrived. Ask, and never send it again. Only a refusal the recipient stated, with its word
            # that it holds nothing, reads failed; an answer that cannot settle it leaves the run unknown.
            try:
                found = lookup(c, key, kind)
            except (httpx.HTTPError, Unknown) as e:
                raise Unknown(
                    f"{why}; the lookup did not settle it ({type(e).__name__})"
                ) from None
            if found is not None:
                return found
            if refused:
                raise PermissionError(why)
            raise Unknown(why)

        try:
            r = http.post(
                f"{url}/{kind}", json=req["args"], headers={"idempotency-key": key}
            )
        except httpx.ConnectError:
            raise ConnectionError("recipient unreachable") from None
        except httpx.HTTPError as e:
            # A timeout, or a connection that broke after the request left.
            return ask(f"no answer from the recipient ({type(e).__name__})")
        if 400 <= r.status_code < 500 and r.status_code not in (408, 409, 429):
            # The recipient answered that it would not take this one. Still, look before calling it failed.
            return ask(f"refused by the recipient ({r.status_code})", refused=True)
        if not r.is_success:
            return ask(f"the recipient answered {r.status_code}")
        try:
            got = r.json()
            id, named = got["id"], got.get("kind", kind)
        except (ValueError, KeyError, TypeError, AttributeError):
            id, named = None, kind
        if not isinstance(id, str) or not id or named != kind:
            return ask("an answer that does not show this delivery")
        return dict(delivered=kind, id=id)

    return execute, lookup
