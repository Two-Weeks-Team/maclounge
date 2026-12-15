"""Who answers a message in a room.

One rule (team spec §1): a plain message goes to ChatGPT. A message that names apps goes only to them. A team task is
planned by Claude and done by ChatGPT. Muse speaks only when a commitment's state changes, never on a message. When the
app a message needs is not connected, the room waits for it: nothing falls back to another app or a paid API.
"""

APPS = ("chatgpt", "claude", "muse")
PURPOSE = dict(chatgpt="draft_context", claude="review_excerpt", muse="status")


def route(mentions=(), team=False, connected=APPS):
    """Returns (apps to ask in order, apps the room must wait for)."""
    named = [a for a in dict.fromkeys(mentions) if a in APPS]
    if named:
        wanted = named
    elif team:
        wanted = ["claude", "chatgpt"]
    else:
        wanted = ["chatgpt"]
    missing = [a for a in wanted if a not in connected]
    return [a for a in wanted if a in connected], missing


def on_change(kind):
    """Muse follows up only on a change of state: a new or moved date, a late answer, a result or the user's own reply."""
    return ["muse"] if kind in ("revised", "resolved", "result", "late") else []
