"""No provider request. Use the real admission writer on a synthetic local journal."""

from dataclasses import replace
from datetime import datetime, timedelta, timezone
import json

import pytest

from lounge import cache_metrics as metrics, model_journal as journal
from lounge.cache_trial import WEEK
from test_cache_metric_receipts import sample
from test_cache_metrics import SCOPE, inputs, query, save
import test_cache_trial_host as c7_cases

book = c7_cases.book
START = 1893456000


def at(instant):
    return datetime.fromtimestamp(instant, timezone(timedelta(hours=9)))


def row(instant, size=100):
    t = at(instant)
    return dict(
        at=t.isoformat(timespec="seconds"),
        day=t.date().isoformat(),
        model="private:local",
        input_bytes=size,
    )


def records(stream, *, keep_move=False):
    tag = metrics.Journal(
        "A",
        "P",
        "epoch",
        "file-epoch",
        True,
        True,
        metrics.journal_stamp(stream.fileno()),
    )
    if keep_move:
        r = sample("move")
        r["proposed"]["at"] += START
        r["moved"]["at"] += START
        grant, src = inputs(r)
    else:
        grant = metrics.Grant(SCOPE, True, True, None, ())
        src = metrics.Records(None)
    return replace(grant, journal=tag), replace(src, journal_fd=stream.fileno())


def result(book, g, src, **kw):
    return query(book, g, src, start=START, as_of=START + WEEK, **kw)


def test_each_real_admission_and_retry_not_budget_refusal(book, tmp_path, monkeypatch):
    path = tmp_path / "attempts.jsonl"
    monkeypatch.setenv("LOUNGE_MODEL_JOURNAL", str(path))

    class Clock:
        now = classmethod(lambda cls, tz: at(instant))

    monkeypatch.setattr(journal, "datetime", Clock)
    instant = START - 1
    # The setup line and both same-second attempts share a KST day.
    monkeypatch.setenv("LOUNGE_MODEL_BUDGET", '{"calls":3}')
    journal.admit("private:local", 10)
    instant = START
    for _ in range(2):
        journal.admit("private:local", 100)
    with pytest.raises(journal.OverBudget):
        journal.admit("private:local", 777)
    instant = START + WEEK - 1
    journal.admit("private:local", 50)
    instant += 1
    journal.admit("private:local", 30)
    original = path.read_bytes()
    with path.open("rb") as stream:
        stream.seek(4)
        grant, src = records(stream)
        value = result(book, grant, src)
        assert value["spent"] == {"modelRequests": 3, "modelInputBytes": 250}
        assert set(value) == {"version", "fromUTC", "untilUTC", "asOfUTC", "spent"}
        assert "private" not in json.dumps(value)
        assert stream.tell() == 4 and path.read_bytes() == original
        assert result(book, grant, src) == value
        save("requests", value)


@pytest.mark.parametrize("size", [None, False, -1, 1.5, "", 2**63])
def test_unknown_request_size_keeps_attempt_count_only(book, tmp_path, size):
    p = tmp_path / "rows"
    a = row(START + 1, size)
    if size is None:
        a.pop("input_bytes")
    p.write_text(json.dumps(a) + "\n" + json.dumps(row(START + 1)) + "\n")
    with p.open("rb") as stream:
        value = result(book, *records(stream))
        assert value["spent"] == {"modelRequests": 2}
        save("partial-size", value)


@pytest.mark.parametrize(
    "mode",
    [
        "malformed",
        "truncated",
        "same key",
        "naive",
        "extra",
        "wrong day",
        "unknown model",
        "outside",
        "empty",
        "not journal",
    ],
)
def test_malformed_journal_cannot_erase_an_independent_move_or_supply_a_partial_total(
    book, tmp_path, mode
):
    line = json.dumps(row(START))
    text = {
        "malformed": line + "\n{\n",
        "truncated": line,
        "same key": line[:-1] + ',"input_bytes":0}\n',
        "naive": line.replace("+09:00", "") + "\n",
        "extra": line[:-1] + ',"attempt":"blocked"}\n',
        "wrong day": json.dumps(dict(row(START), day="2000-01-02")) + "\n",
        "unknown model": json.dumps(dict(row(START), model="")) + "\n",
        "outside": json.dumps(row(START + WEEK)) + "\n",
        "empty": "",
        "not journal": "true\n",
    }[mode]
    path = tmp_path / "rows"
    path.write_text(text)
    with path.open("rb") as stream:
        value = result(book, *records(stream, keep_move=True))
        assert value["observed"]["moves"] == 1 and "spent" not in value


def test_actual_zero_size_is_measured_and_shared_or_changed_journals_hold(
    book, tmp_path
):
    path = tmp_path / "rows"
    path.write_text(json.dumps(row(START, 0)) + "\n")
    with path.open("rb") as stream:
        g, src = records(stream)
        value = result(book, g, src)
        assert value["spent"] == {"modelRequests": 1, "modelInputBytes": 0}
        save("zero-size", value)
        for bad in (
            dict(registration="old"),
            dict(grant="new"),
            dict(device="B"),
            dict(generation=""),
            dict(dedicated=False),
            dict(complete=False),
        ):
            changed = replace(g, journal=replace(g.journal, **bad))
            calls = []
            assert result(book, changed, src, read=lambda: calls.append(True)) is None
            assert not calls
        assert result(book, replace(g, journal=None), src) is None
        assert result(book, g, replace(src, journal_fd=None)) is None
        changed = replace(g, journal=replace(g.journal, generation="rotated"))
        assert result(book, g, src, current=iter([g, g, changed]).__next__) is None
        with path.open("rb+") as writable:
            assert result(book, g, replace(src, journal_fd=writable.fileno())) is None
        with path.open("a") as append:
            append.write(json.dumps(row(START)) + "\n")
        assert result(book, g, src) is None
        assert result(book, *records(stream))["spent"] == {
            "modelRequests": 2,
            "modelInputBytes": 100,
        }
