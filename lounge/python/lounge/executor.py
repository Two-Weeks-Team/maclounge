from cottage.core import canonical, stamp


def mock(c, req, receipt):
    folder = c.path.parent / "mock"
    folder.mkdir(mode=0o700, exist_ok=True)
    path = folder / (receipt["idempotency_key"] + ".json")
    with path.open("x") as f:
        f.write(canonical(req))
    return dict(mock=True, file=path.name)


def tick(c, now=None, execute=mock):
    closed = []
    for req, r in c.claim_executable(now or stamp()):
        try:
            result = execute(c, req, r)
        except Exception as exc:
            closed.append(c.finish(r["id"], False, dict(error=type(exc).__name__)))
        else:
            closed.append(c.finish(r["id"], True, result))
    return closed


def mock_smtp(c, req, receipt):
    """File-only test sink. Append on every delivery so duplicates remain observable."""
    from email.message import EmailMessage

    key = receipt["idempotency_key"]
    folder = c.path.parent / "outbox"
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
    path = c.path.parent / "smtp.jsonl"
    if path.exists() and canonical(key) in path.read_text().splitlines():
        return dict(mock=True, key=key)


def local_files(c, req, receipt):
    """Stage a user-reviewed file locally. No send or calendar API."""
    from datetime import datetime
    from email.message import EmailMessage

    from icalendar import Calendar, Event

    args = req["args"]
    key = receipt["idempotency_key"]
    folder = c.path.parent / "outbox"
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
    path = folder / (key + suffix)
    with path.open("xb") as f:
        f.write(data)
    return dict(file=path.name, local_only=True)
