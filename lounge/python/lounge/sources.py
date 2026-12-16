"""Explicit local inputs. No mailbox enumeration or calendar mutation."""

import json
from datetime import datetime, timedelta
from pathlib import Path

from cottage.core import require, scrub, stamp


def calendar(start, end, rows):
    result = []
    for row in rows:
        for kind, when in [
            (
                "calendar.upcoming",
                datetime.fromisoformat(row["start"]) - timedelta(minutes=30),
            ),
            ("calendar.ended", datetime.fromisoformat(row["end"])),
        ]:
            if datetime.fromisoformat(start) < when <= datetime.fromisoformat(end):
                result.append(
                    dict(
                        ts=stamp(when),
                        source="calendar",
                        kind=kind,
                        subject=row["title"] + " · " + row["start"],
                        payload=dict(
                            row,
                            external_id=row["id"],
                            read_calendar=json.dumps(row, ensure_ascii=False),
                        ),
                    )
                )
    return sorted(result, key=lambda e: e["ts"])


def share(value):
    text = value
    url = None
    if value.startswith("https://"):
        url = value
    elif len(value) < 512 and Path(value).is_file():
        p = Path(value)
        require(
            p.suffix.lower() in (".md", ".txt", ".pdf")
            and p.stat().st_size <= 5_000_000,
            "unsupported document",
        )
        if p.suffix.lower() == ".pdf":
            # A PDF is parsed in an isolated job. Without isolation the document is refused, not read in the host.
            import base64

            from . import sandbox

            try:
                text = sandbox.run(
                    "attachment_text",
                    dict(data=base64.b64encode(p.read_bytes()).decode(), suffix=".pdf"),
                )["text"]
            except sandbox.Unavailable as exc:
                raise ValueError("isolation unavailable") from exc
        else:
            text = p.read_text()
    return dict(
        source="paste",
        kind="user_share",
        subject=scrub(value[:140])[0],
        url=url,
        payload=dict(text=scrub(text[:20000])[0]),
    )


def imported(path, since, mail, cal):
    require(since.endswith("d"))
    start = stamp(days=-int(since[:-1]))
    end = stamp()
    data = json.loads(path.read_text())
    events = calendar(start, end, data.get("calendar", [])) if cal else []
    if mail:
        events.extend(
            dict(x, source="mail", kind="mail_received") for x in data.get("mail", [])
        )
    events.extend(data.get("events", []))
    return sorted(
        [
            e
            for e in events
            if datetime.fromisoformat(start)
            < datetime.fromisoformat(e["ts"])
            <= datetime.fromisoformat(end)
        ],
        key=lambda e: e["ts"],
    )


def focus(c, e):
    if e["kind"] == "focus_summary":
        p = e["payload"]
        return max(
            [p.get("seconds", 0)]
            + [
                r["seconds"]
                for r in p.get("items", [])
                if r["app"] in ("Cursor", "Xcode", "Visual Studio Code", "Pages")
            ]
        )
    rows = c.data(
        "SELECT data FROM events WHERE json_extract(data,'$.kind')='focus_summary' AND json_extract(data,'$.ts')>=? ORDER BY rowid DESC LIMIT 3",
        stamp(minutes=-31),
    )
    return sum(focus(c, r) for r in rows)


def report(c):
    held = c.data(
        "SELECT e.data FROM verdicts v JOIN events e ON e.id=v.event WHERE json_extract(v.data,'$.decision')='hold' AND json_extract(e.data,'$.ts')>=?",
        stamp(hours=-24),
    )
    return dict(
        source="rhythm",
        kind="day_report",
        subject=stamp()[:10] + " 하루 보고",
        payload=dict(text="보류한 항목 · " + " / ".join(e["subject"] for e in held)),
    )
