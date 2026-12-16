"""A draft may name only the dates its sources name, year included, and phone masking keeps dates."""

import pytest
from cottage.core import Core

ARRIVED = "2026-12-16T09:00:00+09:00"


@pytest.fixture(params=["ref", "rust"])
def c(request, tmp_path):
    return Core(tmp_path / "lounge.db", request.param)


def cited(c, source):
    _, e = c.ingest(
        dict(
            source="paste",
            kind="user_share",
            subject="시안",
            ts=ARRIVED,
            payload=dict(text=source, attendees=["min@example.invalid"]),
        )
    )
    x = c.add_evidence(dict(event_id=e["id"], source_ref="mail", excerpt=source))
    v = c.record_verdict(dict(event_id=e["id"], decision="act", evidence_ids=[x["id"]]))
    return v, x


def propose(c, source, tool="send_email", **args):
    v, _ = cited(c, source)
    if tool == "send_email":
        args = dict(to="min@example.invalid", subject="시안", body=args["body"])
    return c.request_approval(
        dict(verdict_id=v["id"], tool=tool, evidence_ids=v["evidence_ids"], args=args)
    )


@pytest.mark.parametrize(
    "source, body",
    [
        ("2026년 12월 17일 전달", "2026년 12월 17일 전달"),
        ("2026년 12월 17일 전달", "12월 17일 전달"),
        ("2026년 12월 17일 전달", "17일 전달"),
        ("2026년 12월 17일 전달", "2026-12-17 전달"),
        ("2026-12-17 전달", "2026-12-17 전달"),
        ("2026-12-17 전달", "12월 17일 전달"),
        ("12월 17일 전달", "2026년 12월 17일 전달"),
        ("연락처 010-1234-5678, 2026-12-17 전달", "2026-12-17 전달"),
        ("2026년 12월 17일 전달", "2026. 12. 17. 전달"),
        ("2026. 12. 17. 전달", "12월 17일 전달"),
        ("2026년 12월 17일 전달", "12/17 전달"),
        ("2026-12-17 09:30까지 전달", "2026-12-17 전달"),
    ],
)
def test_a_date_the_source_names_is_proposed(c, source, body):
    assert propose(c, source, body=body)["tool"] == "send_email"


@pytest.mark.parametrize(
    "source, body",
    [
        ("2026년 12월 17일 전달", "2027년 12월 17일 전달"),
        ("2026년 12월 17일 전달", "2027-12-17 전달"),
        ("2026년 12월 17일 전달", "12월 18일 전달"),
        ("2026년 12월 17일 전달", "18일 전달"),
        ("2026-12-17 전달", "2027-12-17 전달"),
        ("2026-12-17 전달", "18일 전달"),
        ("2026년 12월 17일 전달", "2026. 12. 18. 전달"),
        ("2026년 12월 17일 전달", "2026.12.18 전달"),
        ("2026년 12월 17일 전달", "12/18 전달"),
        # Read on 16 December, an upcoming 17 December without a year is this year's.
        ("12월 17일 전달", "2027년 12월 17일 전달"),
    ],
)
def test_a_date_beyond_the_source_is_refused(c, source, body):
    with pytest.raises(ValueError, match="date"):
        propose(c, source, body=body)


def test_event_start_must_be_a_sourced_day_and_year(c):
    def event(year):
        return dict(
            title="시안 전달",
            start=f"{year}-12-17T10:00:00+09:00",
            end=f"{year}-12-17T11:00:00+09:00",
            description="",
        )

    ok = propose(c, "2026년 12월 17일 전달", "create_event", **event(2026))
    assert ok["tool"] == "create_event"
    with pytest.raises(ValueError, match="date"):
        propose(c, "2026년 12월 17일 전달", "create_event", **event(2027))


@pytest.mark.parametrize(
    "text, kept, hidden",
    [
        ("전화 010-1234-5678 주세요", None, "010-1234-5678"),
        ("+82 10 1234 5678 로 연락", None, "1234 5678"),
        ("02-123-4567", None, "123-4567"),
        ("2026-12-17 전달", "2026-12-17", None),
        ("2026-12-17 010-1234-5678", "2026-12-17", "1234-5678"),
        ("010-1234-5678 2026-12-17", "2026-12-17", "1234-5678"),
        ("2026.12.17 회의", "2026.12.17", None),
        ("2026. 12. 17. 회의", "2026. 12. 17.", None),
        ("2026-12-17 09:30 시작", "2026-12-17 09:30", None),
        ("2026. 12. 17. 010-1234-5678", "2026. 12. 17.", "1234-5678"),
        ("카드 1234 5678 9012 3456 결제", None, "9012 3456"),
    ],
)
def test_phone_masking_keeps_dates(c, text, kept, hidden):
    _, x = cited(c, text)
    excerpt = x["excerpt"]
    if kept:
        assert kept in excerpt
    if hidden:
        assert hidden not in excerpt and "[removed:" in excerpt


@pytest.mark.parametrize(
    "body",
    [
        "3일 후에 다시 연락드리겠습니다",
        "자료는 2일 뒤에 드릴게요",
        "5일 내로 답드릴게요",
        "4일 만에 정리했어요",
    ],
)
def test_a_span_of_days_is_no_date(c, body):
    """'3일 후' counts days; it names no day of the month, so it needs no source."""
    assert (
        propose(c, "회의 메모: 시안은 다시 보내기로", body=body)["tool"] == "send_email"
    )
