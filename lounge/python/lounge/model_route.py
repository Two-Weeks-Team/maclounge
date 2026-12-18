"""Which allowed model path judges an event, and when that path is held instead (notification plan F).

An everyday change goes to the light path. A review, an attachment, a link or an image goes to the precise path. A light
verdict that cannot decide (information missing or conflicting) is promoted once to the precise path within the same
allowed provider, never twice and never to another provider. A path that is not configured or not ready, a model whose
cost is not confirmed, or a day's budget already spent holds the event with a manual alternative: nothing is called.

Routes come from LOUNGE_MODEL_ROUTES ({"light": "provider:model", "precise": "provider:model"}); without it both paths
use LOUNGE_MODEL. A provider's cost is confirmed only for on-device models (apple, ollama) or by LOUNGE_MODEL_COSTS
({"provider:model": price per call}); anything else is unknown. LOUNGE_MODEL_BUDGET ({"calls": n, "input_bytes": n})
caps one day's model calls across every run. Nothing here calls a model.
"""

import json
import os
import re

from cottage.core import canonical, stamp

LIGHT, PRECISE = "light", "precise"
LOCAL = ("apple", "ollama")
REVIEW = re.compile(r"검토|리뷰|감수|review", re.I)
LINK = re.compile(r"https?://", re.I)
IMAGE = re.compile(r"\.(?:png|jpe?g|gif|heic|webp)$", re.I)
UNSURE = ("info_missing", "conflict")
MANUAL = "Open the source to review this item. Lounge put it on hold without making a decision."


def env_json(name):
    try:
        value = json.loads(os.environ.get(name) or "{}")
    except ValueError:
        return None
    return value if isinstance(value, dict) else None


def known_model(name):
    """A model name this product can run: provider:model, both named; Apple's on-device model only as apple:foundation."""
    if not isinstance(name, str):
        return False
    provider, _, model = name.partition(":")
    if not provider or not model:
        return False
    return name == "apple:foundation" if provider == "apple" else True


def routes():
    """The configured paths, or None when the configuration is unreadable or names something that is not a model."""
    base = os.environ.get("LOUNGE_MODEL", "")
    got = env_json("LOUNGE_MODEL_ROUTES")
    if got is None or set(got) - {LIGHT, PRECISE}:
        return None
    out = {LIGHT: got.get(LIGHT, base), PRECISE: got.get(PRECISE, base)}
    return out if all(known_model(v) for v in out.values()) else None


def count(value):
    """A whole, non-negative count; a flag, a fraction, text or null is no count."""
    return isinstance(value, int) and not isinstance(value, bool) and value >= 0


def budget():
    """The day's limits, or None when they cannot be read or are not whole counts. No limit set is an empty dict."""
    got = env_json("LOUNGE_MODEL_BUDGET")
    if got is None or set(got) - {"calls", "input_bytes"}:
        return None
    return got if all(count(v) for v in got.values()) else None


def over_budget(c, new_bytes):
    """Why one more model call of new_bytes would pass the day's limits, counted across every run today; None when it
    fits. Checked right before each call, not only when the path is chosen."""
    limits = budget()
    if limits is None:
        return "configuration invalid"
    spent = spent_today(c)
    if "calls" in limits and spent["calls"] + 1 > limits["calls"]:
        return "over budget"
    if (
        "input_bytes" in limits
        and spent["input_bytes"] + new_bytes > limits["input_bytes"]
    ):
        return "over budget"
    return None


def needs_precise(e):
    """Why an event needs the precise path: what it carries, not how important it looks."""
    from .retrieval import body

    p = e.get("payload") or {}
    # The same text a search reads (the message's text and body), with its subject and any mail read for it.
    text = " ".join(
        str(x or "") for x in (e.get("subject"), body(e), p.get("read_mail"))
    )
    files = [
        str(a.get("name") or "")
        for a in (p.get("attachments") or [])
        if isinstance(a, dict)
    ]
    why = []
    if REVIEW.search(text):
        why.append("review")
    if files:
        why.append("attachment")
    if any(IMAGE.search(f) for f in files) or p.get("images"):
        why.append("image")
    if LINK.search(text) or e.get("url"):
        why.append("link")
    return why


def cost(model):
    """(confirmed price per call, or None) for a model; an estimate is never taken for a confirmed price."""
    provider = model.partition(":")[0]
    if provider in LOCAL:
        return 0.0
    prices = env_json("LOUNGE_MODEL_COSTS") or {}
    value = prices.get(model)
    if isinstance(value, bool) or not isinstance(value, (int, float)) or value < 0:
        return None
    return float(value)


def spent_today(c):
    """Model calls and input bytes recorded today, across every run."""
    day = stamp()[:10]
    calls = size = 0
    for (data,) in c.q("SELECT data FROM tools"):
        r = json.loads(data)
        if (
            r.get("phase") == "model"
            and r.get("status") == "success"
            and str(r.get("at", "")).startswith(day)
        ):
            calls += 1
            size += int(r.get("input_bytes") or 0)
    # Requests sent to a provider outside this Mac today, from any run: retries and failures count too.
    from .model_journal import spent

    sent = spent()
    return dict(
        calls=max(calls, sent["calls"]), input_bytes=max(size, sent["input_bytes"])
    )


def choose(c, e, path=None):
    """The path for this event (or the one asked for, when promoting), with what was weighed. hold names why
    nothing may be called; manual says what the person can do instead."""
    from .connections import model_status

    why = needs_precise(e)
    path = path or (PRECISE if why else LIGHT)
    configured = routes()
    model = (configured or {}).get(path) or ""
    base = os.environ.get("LOUNGE_MODEL", "")
    p = e.get("payload") or {}
    size = len(canonical(dict(subject=e.get("subject"), text=p.get("text"))).encode())
    out = dict(
        path=path,
        model=model,
        reasons=why or ["everyday"],
        input_bytes_estimate=size,
        price_confirmed=None,
        spent=spent_today(c),
        hold=None,
        manual=None,
    )
    if configured is None or budget() is None:
        out["hold"] = "configuration invalid"
    elif not model or model.partition(":")[0] != base.partition(":")[0]:
        # Only the provider the person allowed; a path that would leave it is not taken.
        out["hold"] = "no allowed route"
    elif not model_status()["ready"]:
        out["hold"] = "not connected"
    else:
        out["price_confirmed"] = cost(model)
        if out["price_confirmed"] is None:
            out["hold"] = "cost unknown"
        else:
            out["hold"] = over_budget(c, size)
    if out["hold"]:
        out["manual"] = MANUAL
    return out


def promote(c, e, first, verdict):
    """The one promotion a light verdict may get: to the precise path, when the light run could not decide. None when
    it already was precise, decided, or the precise path is held."""
    if first.get("path") != LIGHT or first.get("promoted"):
        return None
    if verdict.get("decision") != "hold" or verdict.get("reason_code") not in UNSURE:
        return None
    second = choose(c, e, PRECISE)
    return None if second["hold"] else dict(second, promoted=True)
