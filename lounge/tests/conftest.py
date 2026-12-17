"""Shared test setup.

Live runs judge with a model path chosen by lounge.model_route, which holds an event when no model is configured or
ready. Tests that run live replace the model itself (agent.live_model) with a scripted one; this fixture stands for the
configuration behind it: Apple's on-device model, which costs nothing per call, reported ready. A test that sets
LOUNGE_MODEL itself keeps its own value. Nothing here reaches a model.
"""

import os

import pytest


@pytest.fixture(autouse=True)
def configured_local_model(monkeypatch):
    if "LOUNGE_MODEL" in os.environ:
        return
    from lounge import foundation

    monkeypatch.setenv("LOUNGE_MODEL", "apple:foundation")
    monkeypatch.setattr(foundation, "available", lambda: None)


@pytest.fixture(autouse=True)
def private_model_journal(monkeypatch, tmp_path_factory):
    """Each test counts provider requests in a journal of its own, so the day's real requests never change a test
    and a test never spends the day's budget. An opted-in live run keeps the journal it was given."""
    if os.getenv("LOUNGE_LIVE_DECISION") == "1" and os.getenv("LOUNGE_MODEL_JOURNAL"):
        return
    monkeypatch.setenv(
        "LOUNGE_MODEL_JOURNAL",
        str(tmp_path_factory.mktemp("journal") / "model-attempts.jsonl"),
    )
