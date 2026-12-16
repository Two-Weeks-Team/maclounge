"""Tracing stays off in every run of the product, whatever the environment says: no DNS lookup, no connection and
no upload, also for the runs a graph starts inside itself."""

import collections
import socket

import pytest
from cottage.core import Core

BACKENDS = ["ref", "rust"]


@pytest.fixture
def egress(monkeypatch):
    """Counts every name lookup and connection the process tries, and refuses them all."""
    attempts = collections.Counter()

    def refuse(kind):
        def refused(*args, **kwargs):
            attempts[kind] += 1
            raise OSError("network disabled in this test")

        return refused

    monkeypatch.setattr(socket.socket, "connect", refuse("connect"))
    monkeypatch.setattr(socket.socket, "connect_ex", refuse("connect"))
    monkeypatch.setattr(socket, "getaddrinfo", refuse("dns"))
    monkeypatch.setattr(socket, "create_connection", refuse("connect"))
    return attempts


@pytest.fixture
def traced_environment(monkeypatch):
    """A parent environment that asks for tracing, with a dummy key and an address nothing listens on."""
    from langsmith import utils

    for name in ("LANGSMITH_TRACING", "LANGCHAIN_TRACING_V2", "LANGSMITH_TRACING_V2"):
        monkeypatch.setenv(name, "true")
    monkeypatch.setenv("LANGSMITH_API_KEY", "lsv2-dummy-trace-key")
    monkeypatch.setenv("LANGSMITH_ENDPOINT", "http://127.0.0.1:9")
    monkeypatch.setenv("LANGSMITH_PROJECT", "must-not-exist")
    utils.get_env_var.cache_clear()
    yield
    utils.get_env_var.cache_clear()


def flush():
    """Gives a background tracer every chance to send what it queued."""
    import time

    from langchain_core.tracers.langchain import wait_for_all_tracers

    wait_for_all_tracers()
    time.sleep(0.3)


def meeting(c):
    """A meeting that runs the agent through its model and tools, up to an approval."""
    import json

    from lounge.paths import ROOT
    from lounge.runner import handle, seed

    seed(c)
    return handle(c, json.loads((ROOT / "fixtures/meeting.json").read_text()), "replay")


@pytest.mark.parametrize("backend", BACKENDS)
def test_off_overrides_environment(tmp_path, backend, traced_environment, egress):
    c = Core(tmp_path / "lounge.db", backend)
    e = meeting(c)
    flush()
    assert c.trace(e["id"])["approval_requests"]
    assert not egress, dict(egress)


def test_replayed_scene_no_egress(tmp_path, traced_environment, egress):
    from lounge.scenes import SCENARIOS

    _, checks = SCENARIOS["R01"](tmp_path / "case")
    flush()
    assert checks and all(checks.values())
    assert not egress, dict(egress)


@pytest.mark.parametrize("backend", BACKENDS)
def test_nested_run_no_egress(tmp_path, backend, traced_environment, egress):
    """A caller that turned tracing on around the product does not turn it on inside it."""
    from langsmith.run_helpers import tracing_context

    c = Core(tmp_path / "lounge.db", backend)
    with tracing_context(enabled=True):
        e = meeting(c)
    flush()
    assert c.trace(e["id"])["approval_requests"]
    assert not egress, dict(egress)
