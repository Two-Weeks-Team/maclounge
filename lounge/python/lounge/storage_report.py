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
RUNNING = re.compile(r"진행\s*중|실행\s*중|돌고\s*있")
FINISHED = re.compile(r"완료|끝난|끝났|마친|마쳤")


def jobs_known(jobs, payload):
    """True only when the job record was read in this run and the Mac could read it."""
    return (
        bool(jobs) and UNKNOWN not in jobs and (payload or {}).get("jobs") != "unknown"
    )


def tool_names(entries):
    """The tool in each job the Mac named, as in "maclounge · xcodebuild · 26": its second part, lowercased."""
    out = set()
    for entry in entries:
        parts = [p.strip() for p in entry.split("·")]
        if len(parts) >= 2 and parts[1]:
            out.add(parts[1].split()[0].lower())
    return out


def job_states(sentence, names):
    """(name, "running" | "finished") for each state word in the sentence and the job it goes with."""
    found = sorted(
        (m.start(), m.group(0).lower())
        for name in names
        for m in re.finditer(
            r"(?<![A-Za-z])" + re.escape(name) + r"(?![A-Za-z])", sentence, re.I
        )
    )
    states = sorted(
        [(m.start(), "running") for m in RUNNING.finditer(sentence)]
        + [(m.start(), "finished") for m in FINISHED.finditer(sentence)]
    )
    out = []
    for at, state in states:
        after = [n for pos, n in found if pos > at]
        before = [n for pos, n in found if pos < at]
        if after or before:
            out.append((after[0] if after else before[-1], state))
    return out


def jobs_in(read):
    """The jobs the record names: those running, then those finished, by the names the Mac sent."""
    running = re.findall(r"^진행 중: ([^,\n]+)", read, re.M)
    done = re.findall(r"^완료: ([^,\n]+)", read, re.M)
    return running, done


def basis(read, known):
    """Lines the product adds under the model's words, from the Mac's own record: the reasons it gave, a cause
    candidate or why there is none, and what to look at next."""
    lines = [x for x in read.splitlines() if x.startswith(("사유:", "추세:"))]
    running, done = jobs_in(read) if known else ([], [])
    if not known:
        lines.append("원인 후보: 미상 (작업 기록을 읽지 못함)")
        lines.append("다음 확인: Mac의 디스크 공간 검사에서 큰 폴더부터")
    elif running:
        lines.append(
            "원인 후보 (Mac 작업 기록): 진행 중 "
            + ", ".join(dict.fromkeys(running[:2]))
        )
        lines.append("다음 확인: Mac의 디스크 공간 검사에서 이 작업의 빌드 산출물부터")
    elif done:
        lines.append(
            "원인 후보 (Mac 작업 기록): 최근 완료 " + ", ".join(dict.fromkeys(done[:2]))
        )
        lines.append("다음 확인: Mac의 디스크 공간 검사에서 이 작업이 남긴 산출물부터")
    else:
        lines.append("원인 후보: 작업 기록에 없음 (진행 중·최근 완료 작업 없음)")
        lines.append("다음 확인: Mac의 디스크 공간 검사에서 큰 폴더부터")
    return "\n".join(lines)


def problems(content, read, known):
    """Why these words may not be shown, or nothing. `read` is what this run read; `known` whether the job record
    was read and readable."""
    out = []
    # Reading the record is not finding a job in it: a cause is a job only when the record names one.
    running, done = jobs_in(read) if known else ([], [])
    has_jobs = bool(running or done)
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
        if not has_jobs and CAUSE.search(sentence) and JOB.search(sentence):
            out.append("job blamed unread")
        # A job's state is the record's: running only if one runs, finished only if one finished.
        if JOB.search(sentence) and RUNNING.search(sentence) and not running:
            out.append("running job not in record")
        # And each job named keeps its own state, even when some other job is in that state. A state word goes with
        # the next job named after it ("진행 중인 xcodebuild"), or the last one before it when none follows
        # ("gradle 작업이 끝났"), so two jobs in one sentence are each checked.
        for name, state in job_states(sentence, tool_names(running + done)):
            if state == "running" and name not in tool_names(running):
                out.append(f"{name} is not running in the record")
            if state == "finished" and name not in tool_names(done):
                out.append(f"{name} has not finished in the record")
        if JOB.search(sentence) and FINISHED.search(sentence) and not done:
            out.append("finished job not in record")
        for m in REMOVE.finditer(sentence):
            if m.group(1) in ("삭제", "지우", "지워") and KEPT.match(sentence, m.end()):
                continue
            out.append("removal advice")
    return sorted(set(out))
