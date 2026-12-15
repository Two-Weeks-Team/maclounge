import json

from cottage.core import stamp

from .executor import tick
from .graph.improve import improve
from .paths import ROOT
from .runner import handle, resolve


def demo(c, pause=False):
    events = json.loads((ROOT / "fixtures/demo.json").read_text())
    for i, event in enumerate(events[:-2]):
        e = handle(c, event, "replay")
        for r in c.trace(e["id"])["approval_requests"]:
            if c.wait_decision(r["id"]):
                continue
            if i in (0, 8):
                resolve(c, r, "approve")
            elif i in (10, 11, 12):
                resolve(c, r, "reject", message="사내 회의는 메모로 충분합니다.")
    tick(c, stamp(seconds=11))
    p = improve(c, defer=True)
    c.publish_morning()  # Advance the fixture to the next morning.
    if pause:
        return p
    c.decide_proposal(p["id"], "approve")
    handle(c, events[-2], "replay")
    c.rollback("meeting", 1)
    handle(c, events[-1], "replay")
    print(p["rationale"])
