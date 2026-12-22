"""Non-executing conversation previews for the local team prototype."""

from dataclasses import dataclass
import re
import unicodedata


@dataclass(frozen=True, slots=True)
class Intent:
    kind: str
    request_id: str | None
    next_action: str


def _kind(text):
    # A bounded vocabulary for the synthetic examples. Only direct replies
    # can refer to a pending card. Never search a pasted passage for consent.
    if re.search(r"(어때|어떨까|볼까|있을까)(요)?[?]?$", text):
        return "exploration"
    if text.endswith(("?", "나요", "언제야", "왜", "돼요")):
        return "question"
    if re.fullmatch(
        r"(?:잠깐 |일단 |아직 )?(보류해|멈춰 줘|진행하지 마|나중에(?: 다시 보자)?|다음에 하자)",
        text,
    ):
        return "defer"
    if re.fullmatch(r"(?:(?:이 |방금 )?요청을? )?(취소|철회)해(?: 줘)?", text):
        return "cancel"
    if re.fullmatch(r"(?:이대로 |그대로 )?(진행|승인)해(?: 줘)?", text):
        return "approval"
    if text in ("응", "네", "좋아", "좋아요", "좋네"):
        return "agreement"
    if re.fullmatch(r"(알아서 (?:처리)?해|네가 판단해 줘|맡길게)", text):
        return "delegation"
    if re.search(r"(?:^| )(고쳐|바꿔|수정해|정리해|저장해)(?: 줘)?$", text):
        return "instruction"
    return "unknown"


def _valid_scope(context):
    revision = context.get("revision")
    return (
        type(revision) is int
        and revision > 0
        and all(
            isinstance(context.get(k), str) and context[k].strip()
            for k in ("room", "sender", "case_id")
        )
        and isinstance(context.get("pending_ids"), list)
    )


def _target(context):
    pending = context.get("pending_ids")
    turn = context.get("previous_turn")
    if not isinstance(turn, dict) or len(pending) != 1:
        return None
    request = pending[0]
    if (
        not isinstance(request, str)
        or not request.strip()
        or request != turn.get("request_id")
    ):
        return None
    if type(turn.get("revision")) is not int or any(
        context[k] != turn.get(k) for k in ("room", "sender", "case_id", "revision")
    ):
        return None
    question = turn.get("text")
    if isinstance(question, str) and re.fullmatch(
        r"[가-힣a-zA-Z0-9 ._-]+(?:을|를) 검토할까요\?", question.strip()
    ):
        return request
    return None


def resolve(text, context):
    """Return a display hint only. The caller supplies the current room snapshot."""
    text = unicodedata.normalize("NFC", text).strip().rstrip("!.").strip()
    quoted = re.search(r"""["'‘’“”`「」:\n>]|：""", text)
    if quoted and text.endswith("?"):
        return Intent("question", None, "answer")
    if context.get("origin") != "user" or quoted:
        # A source may contain the same words as a direct request.
        fragment = text.rsplit(":", 1)[-1].strip().strip("\"'‘’“”")
        return Intent(_kind(fragment), None, "answer")
    kind = _kind(text)
    if kind in ("question", "exploration") or text == "좋네":
        return Intent(kind, None, "answer")
    if not _valid_scope(context) or re.search(r"하지 말|하지마|하지 마세요", text):
        return Intent(kind, None, "clarify")
    if kind == "agreement" and context.get("pending_ids") == []:
        return Intent(kind, None, "answer")
    can_propose = context.get("role") in ("researcher", "reviewer")
    if kind == "instruction" and can_propose:
        return Intent(kind, None, "propose")
    target = _target(context)
    if target:
        if kind in ("approval", "agreement"):
            return Intent(kind, target, "review")
        if kind in ("defer", "cancel"):
            return Intent(kind, target, kind)
        if kind == "delegation" and can_propose:
            return Intent(kind, target, "propose")
    return Intent(kind, None, "clarify")
