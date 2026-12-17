"""Requests to a provider outside this Mac are counted before they leave, retries and failures included, across
processes that share the journal; a request past the day's budget is never sent."""

import json

import httpx
import pytest
from lounge import model_journal
from lounge.model_route import spent_today


@pytest.fixture
def journal(tmp_path, monkeypatch):
    monkeypatch.setenv("LOUNGE_MODEL_JOURNAL", str(tmp_path / "attempts.jsonl"))
    monkeypatch.setenv(
        "LOUNGE_MODEL_BUDGET", json.dumps(dict(calls=3, input_bytes=100))
    )
    return tmp_path / "attempts.jsonl"


def test_each_request_is_counted_and_the_limit_is_never_passed(journal):
    sent = []

    def answer(request):
        sent.append(request)
        return httpx.Response(500, json=dict(error="synthetic failure"))

    client, _ = model_journal.clients(
        "openai:test", transport=httpx.MockTransport(answer)
    )
    for _ in range(3):
        # A failed request still counts.
        assert (
            client.post("https://provider.invalid/v1", content=b"x" * 10).status_code
            == 500
        )
    with pytest.raises(model_journal.OverBudget):
        client.post("https://provider.invalid/v1", content=b"x")
    assert len(sent) == 3
    assert model_journal.spent() == dict(calls=3, input_bytes=30)
    rows = [json.loads(line) for line in journal.read_text().splitlines()]
    # Time, model and size only: nothing of the request itself.
    assert all(set(r) == {"day", "at", "model", "input_bytes"} for r in rows)


def test_input_size_is_capped_too(journal):
    client, _ = model_journal.clients(
        "openai:test", transport=httpx.MockTransport(lambda r: httpx.Response(200))
    )
    client.post("https://provider.invalid/v1", content=b"x" * 90)
    with pytest.raises(model_journal.OverBudget):
        client.post("https://provider.invalid/v1", content=b"x" * 20)
    assert model_journal.spent()["calls"] == 1


def test_an_unreadable_budget_sends_nothing(journal, monkeypatch):
    monkeypatch.setenv("LOUNGE_MODEL_BUDGET", "{not json")
    client, _ = model_journal.clients(
        "openai:test", transport=httpx.MockTransport(lambda r: httpx.Response(200))
    )
    with pytest.raises(model_journal.OverBudget):
        client.post("https://provider.invalid/v1", content=b"x")
    assert not journal.exists() or journal.read_text() == ""


def test_the_provider_client_does_not_retry_on_its_own(journal, monkeypatch):
    pytest.importorskip("langchain_openai")
    from lounge import connections

    monkeypatch.setenv("LOUNGE_MODEL", "openai:gpt-test")
    monkeypatch.setenv("OPENAI_API_KEY", "synthetic-not-a-key")
    sent = []

    def answer(request):
        sent.append(request)
        return httpx.Response(500, json=dict(error=dict(message="synthetic failure")))

    real = model_journal.clients
    monkeypatch.setattr(
        model_journal,
        "clients",
        lambda model: real(model, transport=httpx.MockTransport(answer)),
    )
    model = connections.live_model()
    with pytest.raises(Exception):
        model.invoke("hello")
    # One request, counted once: the client made no hidden retry.
    assert len(sent) == 1
    assert model_journal.spent()["calls"] == 1


def test_the_days_spending_includes_requests_from_other_runs(journal, tmp_path):
    from cottage.core import Core
    from lounge.runner import seed

    client, _ = model_journal.clients(
        "openai:test", transport=httpx.MockTransport(lambda r: httpx.Response(200))
    )
    client.post("https://provider.invalid/v1", content=b"x" * 5)
    c = Core(tmp_path / "fresh.db")
    seed(c)
    # A fresh ledger has recorded no call, yet the day already spent one.
    assert spent_today(c)["calls"] == 1
