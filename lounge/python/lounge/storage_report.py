"""What a disk report may say. The card's title is the Mac's own reading (stage, free space, share), so the model's
words carry no numbers at all: they name a cause the records read support and what to look at, never a job the
record does not know, and never advice to delete or empty anything."""

import re

# Amounts, shares and times are the Mac's to state, on the card's title.
NUMBER = re.compile(r"\d+")
# The words of the product and the devices, which every report may use.
OWN = {"mac", "iphone", "maclounge"}
NAME = re.compile(r"[A-Za-z][A-Za-z0-9_-]*(?:\.[A-Za-z0-9_-]+)*")
CAUSE = re.compile(r"원인|때문|탓")
JOB = re.compile(r"작업|빌드|컴파일|build", re.I)
# Removing or emptying anything is never advised; only "do not" right after the verb keeps it out.
REMOVE = re.compile(r"(휴지통|비우|비워|초기화|영구|삭제|지우|지워)")
KEPT = re.compile(r"\s*(?:하|해)?\s*지\s*(?:마|않)")
UNKNOWN = "읽지 못함"


def jobs_known(jobs, payload):
    """True only when the job record was read in this run and the Mac could read it."""
    return (
        bool(jobs) and UNKNOWN not in jobs and (payload or {}).get("jobs") != "unknown"
    )


def problems(content, read, known):
    """Why these words may not be shown, or nothing. `read` is what this run read; `known` whether the job record
    was read and readable."""
    out = []
    names = {w.lower() for w in NAME.findall(read)} | OWN
    # A version stays with the name it was read with ("xcodebuild 26"); alone it would read as an amount.
    versions = {
        (m.group(1).lower(), m.group(2))
        for m in re.finditer(r"([A-Za-z][\w.-]*)\s*(?:·\s*)?(\d+)(?!\d|[.,]\d)", read)
    }
    left = re.sub(
        r"([A-Za-z][\w.-]*)\s*(?:·\s*)?(\d+)(?!\d|[.,]\d)",
        lambda m: (
            m.group(1) if (m.group(1).lower(), m.group(2)) in versions else m.group(0)
        ),
        content,
    )
    if NUMBER.search(left):
        out.append("number in text")
    if {w.lower() for w in NAME.findall(content) if len(w) >= 3} - names:
        out.append("name not read")
    for sentence in re.split(r"(?<=[.!?。])\s+|\n", content):
        if not known and CAUSE.search(sentence) and JOB.search(sentence):
            out.append("job blamed unread")
        for m in REMOVE.finditer(sentence):
            if m.group(1) in ("삭제", "지우", "지워") and KEPT.match(sentence, m.end()):
                continue
            out.append("removal advice")
    return sorted(set(out))
