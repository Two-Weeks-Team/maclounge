"""What a disk report may say: each size and share in the role the Mac gave it, run-out hours the Mac stated, no job
named or blamed that was not read, and no advice to delete anything."""

import re

SIZE = re.compile(r"(\d+(?:\.\d+)?)\s*(TB|GB|MB)(?![A-Za-z])", re.I)
SCALE = {"tb": 1e12, "gb": 1e9, "mb": 1e6}
# A share given as a line ("5% 이하") is a limit; any other share is how much is free now.
PERCENT = re.compile(r"(\d+(?:\.\d+)?)\s*%\s*(이하|이상|미만|초과|선)?")
HOURS = re.compile(r"(\d+(?:\.\d+)?)\s*시간\s*(?:뒤|후|안에|이내|내)")
# The words that say what a size is: free, whole disk, used, expected, left, most, falling, needed.
ROLES = ("여유", "전체", "사용", "예상", "남은", "최대", "감소", "필요")
NAME = re.compile(r"[A-Za-z][A-Za-z0-9_-]*(?:\.[A-Za-z0-9_-]+)*")
UNITS = {"gb", "tb", "mb"}
CAUSE = re.compile(r"원인|때문|탓")
JOB = re.compile(r"작업|빌드|컴파일|build", re.I)
REMOVE = re.compile(r"휴지통|삭제|지우|지워|비우|비워|초기화|영구")
NOT = re.compile(r"않|말고|마세요|금지|없습니다")
UNKNOWN = "읽지 못함"


def segments(text):
    for line in text.splitlines():
        # A decimal point is part of a number, not a break.
        # A role word before a colon names the value after it ("여유: 19.96GB").
        for part in re.split(r"[,/()]|(?<!\d)\.(?!\d)|\.(?=\s|$)", line):
            if part.strip():
                yield part


def sizes(text):
    """Each size stated, with the role words beside it in the same clause."""
    out = []
    for part in segments(text):
        roles = {r for r in ROLES if r in part}
        for n, unit in SIZE.findall(part):
            out.append((round(float(n) * SCALE[unit.lower()] / 1e7), roles))
    return out


def shares(text):
    current, limits = set(), set()
    for n, limit in PERCENT.findall(text):
        (limits if limit else current).add(round(float(n) * 10))
    return current, limits


def problems(content, pressure, jobs):
    """Why this report may not be shown, or nothing. `pressure` and `jobs` are what this run read, or None."""
    read = "\n".join(x for x in (pressure, jobs) if x)
    out = []
    known = sizes(read)
    for value, roles in sizes(content):
        same = [r for v, r in known if v == value]
        if not same:
            out.append("size not read")
        elif roles and not any(roles & r for r in same):
            out.append("size in another role")
    current, limits = shares(read)
    said, said_limits = shares(content)
    if not said <= current:
        out.append("share not read")
    if not said_limits <= limits:
        out.append("limit not read")
    if {float(h) for h in HOURS.findall(content)} - {
        float(h) for h in HOURS.findall(read)
    }:
        out.append("hours not read")
    names = {w.lower() for w in NAME.findall(read)}
    written = {w.lower() for w in NAME.findall(content) if len(w) >= 3}
    if written - names - UNITS:
        out.append("name not read")
    jobs_known = bool(jobs) and UNKNOWN not in jobs
    for sentence in re.split(r"(?<=[.!?。])\s+|\n", content):
        if not jobs_known and CAUSE.search(sentence) and JOB.search(sentence):
            out.append("job blamed unread")
        if REMOVE.search(sentence) and not NOT.search(sentence):
            out.append("removal advice")
    return sorted(set(out))
