"""Explicit local inputs. No mailbox enumeration or calendar mutation."""

import json
import re
from datetime import datetime, timedelta, timezone
from pathlib import Path
from zoneinfo import ZoneInfo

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


URGENT_S = 30 * 60
DEADLINE = re.compile(
    r"마감|제출|기한|회의|미팅|일정|시작|발표|deadline|due|meeting", re.I
)
NOT_NOW = re.compile(r"취소|없던|아니|않|지났|지난|cancel|n't|\bnot\b", re.I)
OTHER_DAY = re.compile(
    r"\d+\s*일(?!\s*(?:뒤|후))|내일|모레|다음\s*주|어제|\d+\s*[/.-]\s*\d+"
)
AFTER = re.compile(
    r"(?:(\d{1,3})\s*시간\s*(반)?\s*)?(?:(\d{1,3})\s*분\s*)?(?:뒤|후|내|안에|이내|남)"
)
CLOCK = re.compile(
    r"(오전|오후)?\s*(\d{1,2})\s*(?::\s*(\d{2})|시(?!간)(?:\s*(\d{1,2})\s*분|\s*(반))?)"
)


def urgent(e, now=None):
    """Seconds left when the event's own text names a deadline or meeting due within 30 minutes, read against when
    it arrived and in the source's time zone. None otherwise. A payload's own urgent flag never counts, and neither
    does a cancelled, negated, quoted or past time, or a time on another day."""
    p = e.get("payload") or {}
    text = p.get("text") if isinstance(p.get("text"), str) else e.get("subject") or ""
    try:
        zone = (
            ZoneInfo(p["tz"])
            if isinstance(p.get("tz"), str)
            else ZoneInfo("Asia/Seoul")
        )
    except (KeyError, ValueError):
        zone = ZoneInfo("Asia/Seoul")
    arrived = datetime.fromisoformat(e["ts"].replace("Z", "+00:00")).astimezone(zone)
    now = (now or datetime.now(timezone.utc)).astimezone(zone)
    for line in text.splitlines():
        if line.lstrip().startswith(">"):
            continue
        for sentence in re.split(r"[.!?。]+", line):
            if not DEADLINE.search(sentence) or NOT_NOW.search(sentence):
                continue
            dues = []
            for hours, half_hour, minutes in AFTER.findall(sentence):
                if hours or minutes:
                    total = int(hours or 0) * 60 + (30 if half_hour else 0)
                    dues.append(arrived + timedelta(minutes=total + int(minutes or 0)))
            if not OTHER_DAY.search(sentence):
                for half, hour, colon, minutes, thirty in CLOCK.findall(
                    AFTER.sub("", sentence)
                ):
                    h, m = int(hour), int(colon or minutes or (30 if thirty else 0))
                    if h > 23 or m > 59:
                        continue
                    if half:  # 오전 12시 is midnight, 오후 12시 noon
                        hours = [h % 12 + (12 if half == "오후" else 0)]
                    else:
                        hours = [h] if h >= 12 else [h, h + 12]
                    times = [
                        arrived.replace(hour=x % 24, minute=m, second=0, microsecond=0)
                        for x in hours
                    ]
                    later = [t for t in times if t >= arrived - timedelta(minutes=1)]
                    if later:
                        dues.append(min(later))
            for due in dues:
                left = (due - now).total_seconds()
                if 0 < left <= URGENT_S:
                    return left
    return None


def urgent_now(c, e):
    return urgent_enabled(c) and urgent(e) is not None


def urgent_enabled(c):
    rows = c.q("SELECT data FROM store_items WHERE ns='attention' AND key='urgent'")
    return not rows or json.loads(rows[0][0]).get("enabled", True)


def set_urgent(c, enabled):
    """The user's own switch for the urgent exception during focus."""
    c.q(
        "INSERT OR REPLACE INTO store_items(ns,key,data) VALUES('attention','urgent',?)",
        json.dumps(dict(enabled=bool(enabled))),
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
