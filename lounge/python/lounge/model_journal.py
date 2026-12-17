"""Every request sent to a model provider outside this Mac, counted before it leaves.

The day's budget (LOUNGE_MODEL_BUDGET) is checked on each HTTP request the provider's client makes, so a retry, a
failed call or a call made by a nested agent counts like any other, across every process and ledger that share the
journal (LOUNGE_MODEL_JOURNAL, or model-attempts.jsonl in LOUNGE_HOME). A request that would pass the limit is not
sent. The journal keeps the time, the model, the request size and nothing of the request itself.
"""

import fcntl
import json
import os
from datetime import datetime, timedelta, timezone
from pathlib import Path

KST = timezone(timedelta(hours=9))


class OverBudget(RuntimeError):
    pass


def path():
    named = os.environ.get("LOUNGE_MODEL_JOURNAL")
    if named:
        return Path(named)
    return (
        Path(os.environ.get("LOUNGE_HOME") or Path.home() / ".lounge")
        / "model-attempts.jsonl"
    )


def today():
    return datetime.now(KST).date().isoformat()


def read(day=None):
    day = day or today()
    p = path()
    if not p.exists():
        return []
    out = []
    for line in p.read_text().splitlines():
        try:
            row = json.loads(line)
        except ValueError:
            continue
        if row.get("day") == day:
            out.append(row)
    return out


def spent(day=None):
    rows = read(day)
    return dict(
        calls=len(rows), input_bytes=sum(int(r.get("input_bytes") or 0) for r in rows)
    )


def admit(model, size):
    """Record one request of size bytes to model, or raise OverBudget without recording it."""
    from .model_route import budget

    limits = budget()
    if limits is None:
        raise OverBudget("configuration invalid")
    p = path()
    p.parent.mkdir(parents=True, exist_ok=True)
    with open(p, "a+") as f:
        fcntl.flock(f, fcntl.LOCK_EX)
        try:
            now = spent()
            if "calls" in limits and now["calls"] + 1 > limits["calls"]:
                raise OverBudget("over budget")
            if (
                "input_bytes" in limits
                and now["input_bytes"] + size > limits["input_bytes"]
            ):
                raise OverBudget("over budget")
            f.write(
                json.dumps(
                    dict(
                        day=today(),
                        at=datetime.now(KST).isoformat(timespec="seconds"),
                        model=model,
                        input_bytes=size,
                    )
                )
                + "\n"
            )
            f.flush()
        finally:
            fcntl.flock(f, fcntl.LOCK_UN)


def clients(model, transport=None, async_transport=None):
    """An HTTP client pair whose every request is admitted against the day's budget first."""
    import httpx

    def check(request):
        admit(model, len(request.content or b""))

    async def acheck(request):
        admit(model, len(request.content or b""))

    timeout = httpx.Timeout(90.0, connect=10.0)
    return (
        httpx.Client(
            event_hooks={"request": [check]}, timeout=timeout, transport=transport
        ),
        httpx.AsyncClient(
            event_hooks={"request": [acheck]},
            timeout=timeout,
            transport=async_transport,
        ),
    )
