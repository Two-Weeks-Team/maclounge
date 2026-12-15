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
