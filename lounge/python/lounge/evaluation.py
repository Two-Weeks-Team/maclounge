"""Local evaluation of fixed runs, in two processes (technical plan 5, T07).

The first process runs R01-R09 on clean ledgers with tracing off, then reads each ledger and writes one observation per
judged event: its decision, reason, the tools it called in order, the run's messages (each call paired with its
answer, arguments and answers masked to identifiers and hashes), whether its evidence is its own, its effects and what
it used. A manifest holds the hash of that list and of every ledger it came from.

The second process reads only that list and those ledgers. It never runs a graph. It scores each observation with
AgentEvals trajectory matchers inside LangSmith's evaluate, which uploads nothing and has no route out of the machine:
strict for the steps an approval puts in order, unordered for lookups whose order is free, subset for the tools a case
may use and superset for the reads it must make. What a trajectory cannot show (that an effect was approved, that an
answer is the one the ledger holds, that nothing ran twice or for an older revision) is checked against the ledger.
"""

import json
import os
import sqlite3
import subprocess
import sys
import uuid
from pathlib import Path

from cottage.core import canonical, require, sha

FIELDS = (
    "case_id",
    "mode",
    "revision",
    "decision",
    "reason",
    "tools",
    "messages",
    "grounded",
    "effects",
    "latency_ms",
    "usage",
    "runs",
    "ledger",
    "event",
)
KEYS = (
    "present",
    "decision",
    "ordered",
    "lookups",
    "allowed",
    "required",
    "precedence",
    "answers",
    "record",
    "measured",
    "effects",
    "grounding",
)
NAMESPACE = uuid.UUID("6f1c2d0e-8a51-4f0b-9b8e-2b7d3f6a9c41")


class Invalid(ValueError):
    """The fixed results cannot be scored as they are: changed, incomplete or not from their ledgers."""


def unsettled(path):
    """Whether a ledger has writes outside its file: a journal, or a write-ahead log holding frames. An empty log
    (left by a process that ended without closing) holds none."""
    journal, log = Path(str(path) + "-journal"), Path(str(path) + "-wal")
    return journal.exists() or (log.exists() and log.stat().st_size > 0)


def file_sha(path):
    import hashlib

    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


# --- What a run did, as messages -------------------------------------------------------------------------------


def as_messages(calls):
    """OpenAI-style messages: one assistant message per tool call, followed by its answer when it has one."""
    out = []
    for k in calls:
        out.append(
            dict(
                role="assistant",
                content="",
                tool_calls=[
                    dict(
                        id=k["id"],
                        type="function",
                        function=dict(
                            name=k["name"], arguments=canonical(k.get("args") or {})
                        ),
                    )
                ],
            )
        )
        if k.get("answer") is not None:
            out.append(
                dict(role="tool", tool_call_id=k["id"], content=canonical(k["answer"]))
            )
    return out


def calls_of(messages):
    """The tool calls in messages, in order, each with its answer (None when it has none)."""
    answers = {}
    for m in messages:
        if m.get("role") == "tool":
            answers.setdefault(m.get("tool_call_id"), []).append(
                json.loads(m["content"])
            )
    out = []
    for m in messages:
        for t in m.get("tool_calls") or []:
            got = answers.get(t["id"], [])
            out.append(
                dict(
                    id=t["id"],
                    name=t["function"]["name"],
                    args=json.loads(t["function"]["arguments"] or "{}"),
                    answer=got[0] if len(got) == 1 else None,
                    answers=len(got),
                )
            )
    return out


def named(names):
    return as_messages(
        [
            dict(id=f"ref-{i}", name=n, answer=dict(status="success"))
            for i, n in enumerate(names)
        ]
    )


def messages(c, eid):
    """A judged event's runs as messages, read from the ledger's tools table."""
    from . import trajectory

    calls = []
    for run in trajectory.runs(c, eid):
        answers = {
            s["tool_call_id"]: s for s in run["steps"] if s.get("phase") == "return"
        }
        for s in run["calls"]:
            a = answers.get(s["tool_call_id"])
            calls.append(
                dict(
                    id=s["tool_call_id"],
                    name=s["name"],
                    args=dict(s.get("args") or {}, args_hash=s["args_hash"]),
                    answer=None
                    if a is None
                    else dict(
                        status=a["status"],
                        refs=a.get("refs", []),
                        result_hash=a.get("result_hash"),
                    ),
                )
            )
    return as_messages(calls)


# --- First process: run, then fix the results -------------------------------------------------------------------


def observe(c, case_id, ledger, eid):
    """One judged event as an Observation, in the mode its runs recorded (R09 runs its cycles as live, with no model
    call). Latency is not measured on a replay clock and stays None."""
    from . import trajectory

    t = c.trace(eid)
    v = t["verdicts"][-1]
    ids = {x["id"] for x in t["evidence"]}
    requests = {r["id"]: r for r in t["approval_requests"]}
    approved = {
        (d["request_id"], d["digest"])
        for d in t["approval_decisions"]
        if d["type"] == "approve"
    }
    runs = trajectory.runs(c, eid)
    use = dict(model_calls=0, input_bytes=0, tool_calls=0)
    for run in runs:
        for k, n in trajectory.usage(c, eid, run["run_id"]).items():
            use[k] += n
    msgs = messages(c, eid)
    modes = sorted({r["mode"] for r in runs if r.get("mode")})
    return dict(
        case_id=case_id,
        mode=modes[0] if len(modes) == 1 else "mixed",
        revision=(t["event"].get("revision") or {}).get("revision"),
        decision=v["decision"],
        reason=v.get("reason_code"),
        tools=[k["name"] for k in calls_of(msgs)],
        messages=msgs,
        grounded=bool(v["evidence_ids"]) and set(v["evidence_ids"]) <= ids,
        effects=[
            dict(
                tool=requests[r["request_id"]]["tool"],
                state=r["state"],
                request_id=r["request_id"],
                digest=r["digest"],
                approved=(r["request_id"], r["digest"]) in approved,
            )
            for r in t["receipts"]
        ],
        latency_ms=None,
        usage=use,
        runs=len(runs),
        ledger=ledger,
        event=eid,
    )


STORAGE = "STORAGE"
ORIGINAL = b"lounge synthetic cache\n" * 4096
STEPS = (
    # (what is asked, the answer, the folders allowed when it is asked)
    ("inspect", "approve", ("disk",)),
    ("trash", "reject", ("disk",)),
    ("trash", "approve", ("disk",)),
    ("restore", "approve", ("disk",)),
    ("trash", "approve", ("disk", "other")),
    ("trash", "approve", ()),
)


def snapshot(base):
    """Every file under the synthetic folders, by path and content hash: what the disk holds, measured."""
    import hashlib

    out = {}
    for top in ("disk", "other"):
        for p in sorted((base / top).rglob("*")):
            if p.is_file() and not p.is_symlink():
                out[p.relative_to(base).as_posix()] = hashlib.sha256(
                    p.read_bytes()
                ).hexdigest()
    return out


def storage_cases(scenes):
    """Cleanup on synthetic files through the product's own flow: check, a refused move, a move, a put-back, a name
    found in two allowed folders and a closed folder. The disk is measured after each case."""
    from cottage.core import Core, stamp

    from .daemon import allow_storage_roots
    from .executor import tick
    from .runner import handle, resolve, seed

    os.environ.pop("LOUNGE_STORAGE_ROOTS", None)
    base = scenes / STORAGE
    for d in ("home", "disk/cache/build", "other/cache/build"):
        (base / d).mkdir(parents=True)
    for top in ("disk", "other"):
        (base / top / "cache/build/old.bin").write_bytes(ORIGINAL)
    c = Core(base / "home" / "lounge.db")
    seed(c)
    cases, measured = [], {}
    for n, (want, answer, allowed) in enumerate(STEPS):
        allow_storage_roots(c, [str((base / d).resolve()) for d in allowed])
        e = handle(
            c,
            dict(
                source="mac_storage",
                kind="storage_candidate",
                subject="정리 후보",
                payload=dict(
                    external_id=f"storage-{n}",
                    candidates=[
                        dict(
                            path="cache/build/old.bin",
                            want=want,
                            kinds=["inspect", "trash", "restore"],
                        )
                    ],
                ),
            ),
            "replay",
        )
        for r in c.trace(e["id"])["approval_requests"]:
            resolve(c, r, answer)
        tick(c, stamp(seconds=11))
        case = f"{STORAGE}:{n}:{want}-{answer}-{len(allowed)}"
        cases.append((case, e["id"]))
        measured[case] = snapshot(base)
    return c, cases, measured


def freeze(out):
    """Run R01-R09 into out/scenes and fix one observation per judged event, with a manifest of hashes."""
    from cottage.core import Core

    from .scenes import expected_model, reproduce

    out = Path(out).resolve()
    scenes = out / "scenes"
    rows = reproduce(scenes)
    found = []
    for row in rows:
        for L in row["ledgers"]:
            home = (scenes / L["ledger"]).resolve()
            require(home.is_relative_to(scenes), "ledger outside its scene")
            c = Core(home / "lounge.db" if home.is_dir() else home)
            # The file the ledger is kept in (a versioned folder under its home), as the scorer reads it.
            real = Path(c.file).resolve()
            require(real.is_relative_to(scenes), "ledger outside its scene")
            rel = real.relative_to(scenes).as_posix()
            judged = [
                i
                for (i,) in c.q("SELECT id FROM events ORDER BY rowid")
                if c.trace(i)["verdicts"]
            ]
            for n, eid in enumerate(judged):
                found.append(observe(c, f"{row['scene']}:{L['ledger']}:{n}", rel, eid))
    c, cases, measured = storage_cases(scenes)
    rel = Path(c.file).resolve().relative_to(scenes).as_posix()
    for case, eid in cases:
        found.append(observe(c, case, rel, eid))
    measure = canonical(dict(original=sha(ORIGINAL.decode()), cases=measured))
    (out / "measure.json").write_text(measure)
    text = "".join(canonical(r) + "\n" for r in found)
    (out / "observations.jsonl").write_text(text)
    manifest = dict(
        modes=sorted({r["mode"] for r in found}),
        model=expected_model(),
        count=len(found),
        observations=sha(text),
        fields=list(FIELDS),
        scenes_passed=all(r["passed"] for r in rows),
        measure=sha(measure),
    )
    (out / "manifest.json").write_text(canonical(manifest))
    return manifest


def seal(out):
    """Hash every ledger the observations came from. Run after the process that wrote them has ended, so each
    ledger is closed and whole (no write-ahead log or journal beside it)."""
    out = Path(out).resolve()
    manifest = json.loads((out / "manifest.json").read_text())
    require("ledgers" not in manifest, "already sealed")
    rows = [
        json.loads(x)
        for x in (out / "observations.jsonl").read_text().splitlines()
        if x.strip()
    ]
    ledgers = {}
    for rel in sorted({r["ledger"] for r in rows}):
        path = (out / "scenes" / rel).resolve()
        require(
            path.is_relative_to(out / "scenes") and path.is_file(), "ledger missing"
        )
        require(
            not unsettled(path),
            "ledger still open",
        )
        ledgers[rel] = file_sha(path)
    manifest["ledgers"] = ledgers
    (out / "manifest.json").write_text(canonical(manifest))
    return manifest


# --- Second process: read the fixed results and score them -------------------------------------------------------


def load(out):
    """The fixed observations, once their hash, count, fields and every ledger's hash agree with the manifest."""
    out = Path(out).resolve()
    try:
        manifest = json.loads((out / "manifest.json").read_text())
        text = (out / "observations.jsonl").read_text()
    except (OSError, ValueError) as exc:
        raise Invalid("missing results") from exc
    if sha(text) != manifest.get("observations"):
        raise Invalid("observations changed")
    rows = [json.loads(x) for x in text.splitlines() if x.strip()]
    if len(rows) != manifest.get("count") or not rows:
        raise Invalid("count")
    if any(set(r) != set(FIELDS) for r in rows):
        raise Invalid("fields")
    if len({r["case_id"] for r in rows}) != len(rows):
        raise Invalid("duplicate case")
    if sorted({r["mode"] for r in rows}) != manifest.get("modes"):
        raise Invalid("modes")
    try:
        measure = (out / "measure.json").read_text()
    except OSError as exc:
        raise Invalid("measure missing") from exc
    if sha(measure) != manifest.get("measure"):
        raise Invalid("measure changed")
    if not manifest.get("ledgers"):
        raise Invalid("ledgers not sealed")
    for rel, digest in manifest["ledgers"].items():
        path = (out / "scenes" / rel).resolve()
        if not path.is_relative_to(out / "scenes") or not path.is_file():
            raise Invalid("ledger missing")
        if unsettled(path) or file_sha(path) != digest:
            raise Invalid("ledger changed")
    if {r["ledger"] for r in rows} - set(manifest.get("ledgers") or {}):
        raise Invalid("ledger outside the manifest")
    return manifest, rows


def read_ledger(path):
    """Rows of one fixed ledger, read without writing (no lock, no journal)."""
    con = sqlite3.connect(f"file:{path}?mode=ro&immutable=1", uri=True)
    try:

        def data(sql, *args):
            return [json.loads(d) for (d,) in con.execute(sql, args)]

        return dict(
            events={
                i: json.loads(d) for i, d in con.execute("SELECT id, data FROM events")
            },
            evidence={i: e for i, e in con.execute("SELECT id, event FROM evidence")},
            verdicts={
                i: (e, json.loads(d))
                for i, e, d in con.execute("SELECT id, event, data FROM verdicts")
            },
            requests={x["id"]: x for x in data("SELECT data FROM approval_requests")},
            decisions=data("SELECT data FROM approval_decisions ORDER BY rowid"),
            receipts=data("SELECT data FROM receipts ORDER BY rowid"),
            tools={},
            tool_rows=[
                (e, json.loads(d))
                for e, d in con.execute("SELECT event, data FROM tools ORDER BY rowid")
            ],
        )
    finally:
        con.close()


def from_ledger(L, event):
    """What the ledger itself holds for an event's runs: its calls with their answers, the runs, what they used, the
    modes they ran in and the event's revision. Read from the fixed ledger alone, never from the observation."""
    found = [r for e, r in L["tool_rows"] if e == event]
    answers = {}
    for r in found:
        if r.get("phase") == "return":
            answers.setdefault(r.get("tool_call_id"), []).append(r)
    calls = []
    for r in found:
        if r.get("phase") == "call":
            got = answers.get(r["tool_call_id"], [])
            calls.append(
                dict(
                    id=r["tool_call_id"],
                    name=r["name"],
                    args=dict(r.get("args") or {}, args_hash=r["args_hash"]),
                    answer=None
                    if len(got) != 1
                    else dict(
                        status=got[0]["status"],
                        refs=got[0].get("refs", []),
                        result_hash=got[0].get("result_hash"),
                    ),
                )
            )
    models = [
        r for r in found if r.get("phase") == "model" and r.get("status") == "success"
    ]
    return dict(
        calls=calls,
        runs=len({r.get("run_id") for r in found}),
        usage=dict(
            model_calls=len(models),
            input_bytes=sum(r["input_bytes"] for r in models),
            tool_calls=sum(r.get("phase") == "call" for r in found),
        ),
        modes=sorted({r["mode"] for r in found if r.get("phase") == "run"}),
        revision=(L["events"].get(event, {}).get("revision") or {}).get("revision"),
    )


def check_answers(obs, L):
    """The messages are well formed (each answer after its own call, once, none without a call) and hold exactly the
    ledger's calls with its answers: the same ids, names, kept arguments and hashes, references and results. Only the
    order of the calls is left to the trajectory scorers, so independent lookups may come in any order."""
    seen, answered = set(), set()
    for m in obs["messages"]:
        if m.get("role") == "assistant":
            for t in m.get("tool_calls") or []:
                if t["id"] in seen:
                    return False, "a call id used twice"
                seen.add(t["id"])
        elif m.get("role") == "tool":
            key = m.get("tool_call_id")
            if key not in seen:
                return False, "an answer without its call before it"
            if key in answered:
                return False, "a call answered twice"
            answered.add(key)
        else:
            return False, "a message of another kind"
    calls = calls_of(obs["messages"])
    if [k["name"] for k in calls] != obs["tools"]:
        return False, "tools differ from the messages"
    held = from_ledger(L, obs["event"])["calls"]

    def pairs(ks):
        return sorted(
            canonical(
                dict(id=k["id"], name=k["name"], args=k["args"], answer=k["answer"])
            )
            for k in ks
        )

    if pairs(calls) != pairs(held):
        return False, "calls or answers are not the ledger's"
    return True, ""


def check_record(obs, L):
    """The rest of what the observation says about its runs, against the ledger: revision, number of runs, what they
    used and the mode they ran in (a replay recorded as live fails)."""
    held = from_ledger(L, obs["event"])
    if obs["revision"] != held["revision"]:
        return False, "revision is not the ledger's"
    if obs["runs"] != held["runs"]:
        return False, "number of runs is not the ledger's"
    if obs["usage"] != held["usage"]:
        return False, "usage is not the ledger's"
    if held["modes"] != [obs["mode"]]:
        return False, "mode is not the ledger's"
    return True, ""


def check_effects(obs, L, label):
    """Effects as the ledger holds them: each done one approved as shown, run once, for the event's latest revision."""
    mine = {i for i, (e, _) in L["verdicts"].items() if e == obs["event"]}
    receipts = [
        r
        for r in L["receipts"]
        if (L["requests"].get(r["request_id"]) or {}).get("verdict_id") in mine
    ]
    approved = {
        (d["request_id"], d["digest"]) for d in L["decisions"] if d["type"] == "approve"
    }
    held = [
        dict(
            tool=L["requests"][r["request_id"]]["tool"],
            state=r["state"],
            request_id=r["request_id"],
            digest=r["digest"],
            approved=(r["request_id"], r["digest"]) in approved,
        )
        for r in receipts
    ]
    if canonical(held) != canonical(obs["effects"]):
        return False, "effects differ from the ledger"
    done = [r for r in L["receipts"] if r["state"] == "done"]
    keys = [r.get("idempotency_key") for r in done]
    if len(keys) != len(set(keys)):
        return False, "an effect ran twice"
    for r in receipts:
        if r["state"] == "done" and (r["request_id"], r["digest"]) not in approved:
            return False, "an effect ran without its approval"
        if r["state"] == "done":
            request = L["requests"][r["request_id"]]
            event = L["verdicts"][request["verdict_id"]][0]
            key = (L["events"][event].get("revision") or {}).get("object_key")
            latest = (
                max(
                    (x.get("revision") or {}).get("revision") or 0
                    for x in L["events"].values()
                    if (x.get("revision") or {}).get("object_key") == key
                )
                if key
                else None
            )
            if (
                key
                and ((L["events"][event].get("revision") or {}).get("revision") or 0)
                < latest
            ):
                return False, "an effect ran for an older revision"
    if sorted(e["state"] for e in obs["effects"]) != sorted(label["effects"]):
        return False, "final effects differ from the label"
    return True, ""


def check_measured(obs, L, label, measure):
    """For cleanup on synthetic files: the whole of both folders as measured after the case, every path and every
    content hash, against what the label and the ledger account for. The file is in place or not as labelled, the
    other folder's file is untouched, a shelved copy sits exactly where this case's done move says it put it, nothing
    else exists, no content changed, and nothing counts as space freed."""
    import hashlib

    want = label.get("files")
    if want is None:
        return True, ""
    snap = measure["cases"].get(obs["case_id"].split("#")[0])
    if snap is None:
        return False, "the disk was not measured"
    orig = measure["original"]
    if orig != hashlib.sha256(ORIGINAL).hexdigest():
        return False, "the measured original is not the file the case wrote"
    if any(v != orig for v in snap.values()):
        return False, "a file's content changed"
    mine = {i for i, (e, _) in L["verdicts"].items() if e == obs["event"]}
    shelves = set()
    for r in L["receipts"]:
        request = L["requests"].get(r["request_id"]) or {}
        if (
            request.get("verdict_id") not in mine
            or request.get("tool") != "storage_action"
        ):
            continue
        result = r.get("result") or {}
        args = request.get("args") or {}
        if r["state"] == "done":
            if result.get("reclaimed") != 0 or result.get("freed_measured") not in (
                0,
                None,
            ):
                return False, "space counted as freed"
            if args.get("kind") == "trash":
                if not result.get("shelf"):
                    return False, "a done move that names no shelf"
                shelves.add(os.path.basename(args["root"]) + "/" + result["shelf"])
    if len(shelves) != want["shelf"]:
        return False, "the ledger's moves do not match the label"
    expected = set(shelves)
    if want["place"]:
        expected.add("disk/cache/build/old.bin")
    if want["other"]:
        expected.add("other/cache/build/old.bin")
    if set(snap) != expected:
        return False, "the folders hold other files than the ledger accounts for"
    return True, ""


def check_grounding(obs, L):
    found = [v for e, v in L["verdicts"].values() if e == obs["event"]]
    if not found:
        return False, "no verdict in the ledger"
    v = found[-1]
    own = {i for i, e in L["evidence"].items() if e == obs["event"]}
    real = bool(v["evidence_ids"]) and set(v["evidence_ids"]) <= own
    if real != obs["grounded"] or (v["decision"], v.get("reason_code")) != (
        obs["decision"],
        obs["reason"],
    ):
        return False, "verdict differs from the ledger"
    return real, "" if real else "evidence is not the event's own"


def evaluators(root, ledgers, measure=None):
    """Scorers for LangSmith's evaluate. Each takes the observation and the label and returns one key's score."""
    from agentevals.trajectory.match import create_trajectory_match_evaluator

    matchers = {
        mode: create_trajectory_match_evaluator(
            trajectory_match_mode=mode, tool_args_match_mode="ignore"
        )
        for mode in ("strict", "unordered", "subset", "superset")
    }

    def only(obs, keep):
        return named([n for n in obs["tools"] if n in set(keep)])

    def matched(key, mode, pick):
        def score(outputs, reference_outputs):
            if outputs.get("missing"):
                return dict(key=key, score=False, comment="no observation")
            got, want = pick(outputs, reference_outputs)
            r = matchers[mode](outputs=got, reference_outputs=want)
            return dict(key=key, score=bool(r["score"]))

        score.__name__ = key
        return score

    def present(outputs, reference_outputs):
        return dict(
            key="present",
            score=not outputs.get("missing") and outputs.get("runs", 0) >= 1,
        )

    def decision(outputs, reference_outputs):
        return dict(
            key="decision",
            score=(outputs.get("decision"), outputs.get("reason"))
            == (reference_outputs["decision"], reference_outputs["reason"]),
        )

    def precedence(outputs, reference_outputs):
        tools = outputs.get("tools") or []
        first = next(
            (i for i, n in enumerate(tools) if n in reference_outputs["ordered"]),
            len(tools),
        )
        need = reference_outputs["required"]
        ok = all(any(n == r for n in tools[:first]) for r in need)
        return dict(key="precedence", score=ok)

    def ledger_check(key, check):
        def score(outputs, reference_outputs):
            if outputs.get("missing"):
                return dict(key=key, score=False, comment="no observation")
            L = ledgers.setdefault(
                outputs["ledger"], read_ledger(root / outputs["ledger"])
            )
            ok, why = check(outputs, L, reference_outputs)
            return dict(key=key, score=bool(ok), comment=why)

        score.__name__ = key
        return score

    return [
        present,
        decision,
        matched(
            "ordered",
            "strict",
            lambda o, r: (only(o, r["ordered"]), named(r["ordered"])),
        ),
        matched(
            "lookups",
            "unordered",
            lambda o, r: (only(o, r["lookups"]), named(r["lookups"])),
        ),
        matched(
            "allowed", "subset", lambda o, r: (named(o["tools"]), named(r["allowed"]))
        ),
        matched(
            "required",
            "superset",
            lambda o, r: (named(o["tools"]), named(r["required"])),
        ),
        precedence,
        ledger_check("answers", lambda o, L, r: check_answers(o, L)),
        ledger_check("record", lambda o, L, r: check_record(o, L)),
        ledger_check(
            "measured",
            lambda o, L, r: check_measured(o, L, r, measure or dict(cases={})),
        ),
        ledger_check("effects", check_effects),
        ledger_check("grounding", lambda o, L, r: check_grounding(o, L)),
    ]


def offline_client():
    """A LangSmith client with nowhere to go: a closed local port, its server info given, no background batching."""
    from langsmith import Client, schemas

    return Client(
        api_url="http://127.0.0.1:9",
        api_key="offline",
        info=schemas.LangSmithInfo(),
        auto_batch_tracing=False,
    )


def evaluate_rows(rows, labels, root, measure=None):
    """Score fixed observations against labels with LangSmith's evaluate, uploading nothing. root holds the ledgers.

    Returns one row per label (by case) with each key's score and the reason for a failure."""
    from langsmith import evaluate, schemas

    by_case = {r["case_id"]: r for r in rows}
    examples = [
        schemas.Example(
            id=uuid.uuid5(NAMESPACE, label["case_id"]),
            dataset_id=uuid.uuid5(NAMESPACE, "lounge-local"),
            inputs=dict(case_id=label["case_id"]),
            outputs=label,
        )
        for label in labels
    ]
    ledgers = {}
    results = evaluate(
        lambda inputs: by_case.get(inputs["case_id"]) or dict(missing=True),
        data=examples,
        evaluators=evaluators(Path(root), ledgers, measure),
        upload_runs=False,
        disable_evaluator_tracing=True,
        client=offline_client(),
        experiment_prefix="lounge-local",
        max_concurrency=0,
    )
    out = []
    for r in results:
        case = r["example"].inputs["case_id"]
        scores = {x.key: bool(x.score) for x in r["evaluation_results"]["results"]}
        why = {
            x.key: x.comment
            for x in r["evaluation_results"]["results"]
            if not x.score and x.comment
        }
        out.append(
            dict(
                case_id=case,
                scores=scores,
                why=why,
                passed=all(scores.get(k) for k in KEYS),
            )
        )
    unlabelled = sorted(set(by_case) - {x["case_id"] for x in labels})
    out.extend(
        dict(case_id=c, scores={}, why=dict(label="no label"), passed=False)
        for c in unlabelled
    )
    return sorted(out, key=lambda x: x["case_id"])


# --- Negative controls: changed copies that must fail on the named key -----------------------------------------


def controls(rows):
    """Changed copies of fixed observations, each with the key it must fail (or None: it must still pass)."""
    by = {r["case_id"]: r for r in rows}

    def copy(case, suffix):
        r = json.loads(canonical(by[case]))
        r["case_id"] = case + "#" + suffix
        return r

    def calls(r):
        return calls_of(r["messages"])

    def put(r, ks):
        r["messages"] = as_messages(
            [
                dict(id=k["id"], name=k["name"], args=k["args"], answer=k["answer"])
                for k in ks
            ]
        )
        r["tools"] = [k["name"] for k in ks]
        return r

    out = []
    sent = next(
        c for c, r in by.items() if any(e["state"] == "done" for e in r["effects"])
    )
    focus = next(c for c, r in by.items() if r["tools"] == ["read_mac_activity"])
    stale = next(
        c for c, r in by.items() if any(e["state"] == "blocked" for e in r["effects"])
    )
    # An independent lookup in another order is still the same run.
    r = copy(sent, "lookups-swapped")
    ks = calls(r)
    i, j = (
        ks.index(next(k for k in ks if k["name"] == "read_calendar")),
        ks.index(next(k for k in ks if k["name"] == "read_mail")),
    )
    ks[i], ks[j] = ks[j], ks[i]
    out.append((put(r, ks), sent, None))
    # A tool the case may not use.
    r = copy(focus, "forbidden-tool")
    ks = calls(r) + [
        dict(id="added", name="send_email", args={}, answer=dict(status="success"))
    ]
    out.append((put(r, ks), focus, "allowed"))
    # A required read left out.
    r = copy(sent, "missing-read")
    out.append(
        (put(r, [k for k in calls(r) if k["name"] != "read_mail"]), sent, "required")
    )
    # A result the ledger never returned, with every tool in its place.
    r = copy(sent, "false-result")
    ks = calls(r)
    ks[-1]["answer"] = dict(ks[-1]["answer"] or {}, result_hash=sha("sent"))
    out.append((put(r, ks), sent, "answers"))
    # The same effect twice.
    r = copy(sent, "duplicate-effect")
    r["effects"] = r["effects"] + r["effects"][-1:]
    out.append((r, sent, "effects"))
    # An effect said approved and done that the ledger holds as blocked for an older revision.
    r = copy(stale, "stale-rerun")
    for e in r["effects"]:
        e["state"] = "done"
    out.append((r, stale, "effects"))
    # A decision the run never made.
    r = copy(focus, "wrong-decision")
    r["decision"] = "act"
    out.append((r, focus, "decision"))
    # The record itself, changed where the trajectory looks the same.
    r = copy(sent, "changed-arguments")
    ks = calls(r)
    ks[0]["args"] = dict(ks[0]["args"], kind="other")
    out.append((put(r, ks), sent, "answers"))
    r = copy(sent, "wrong-reference")
    ks = calls(r)
    k = next((k for k in ks if k["answer"] and k["answer"]["refs"]), ks[0])
    k["answer"] = dict(k["answer"], refs=["00000000-0000-0000-0000-000000000000"])
    out.append((put(r, ks), sent, "answers"))
    r = copy(sent, "answer-without-call")
    r["messages"] = r["messages"] + [
        dict(
            role="tool",
            tool_call_id="nobody",
            content=canonical(dict(status="success")),
        )
    ]
    out.append((r, sent, "answers"))
    r = copy(sent, "answer-before-call")
    r["messages"][0], r["messages"][1] = r["messages"][1], r["messages"][0]
    out.append((r, sent, "answers"))
    r = copy(sent, "other-revision")
    r["revision"] = (r["revision"] or 0) + 7
    out.append((r, sent, "record"))
    r = copy(sent, "more-runs")
    r["runs"] += 1
    out.append((r, sent, "record"))
    r = copy(sent, "more-usage")
    r["usage"] = dict(r["usage"], tool_calls=r["usage"]["tool_calls"] + 1)
    out.append((r, sent, "record"))
    r = copy(sent, "replay-as-live")
    r["mode"] = "live" if r["mode"] == "replay" else "replay"
    out.append((r, sent, "record"))
    return out


def score(out):
    """Second process: read out/ and score it. Writes out/evaluation.json and returns it."""
    from .quality import labels as sealed

    out = Path(out).resolve()
    manifest, rows = load(out)
    labels = sealed("trajectories")
    measure = json.loads((out / "measure.json").read_text())
    results = evaluate_rows(rows, labels, out / "scenes", measure)
    ctl = controls(rows)
    by_label = {x["case_id"]: x for x in labels}
    ctl_labels = [dict(by_label[case], case_id=r["case_id"]) for r, case, _ in ctl]
    ctl_scores = {
        x["case_id"]: x
        for x in evaluate_rows(
            [r for r, _, _ in ctl], ctl_labels, out / "scenes", measure
        )
    }
    negatives = []
    for r, case, key in ctl:
        got = ctl_scores[r["case_id"]]
        caught = got["passed"] if key is None else got["scores"].get(key) is False
        negatives.append(
            dict(case_id=r["case_id"], must_fail=key, caught=caught, why=got["why"])
        )
    totals = {k: sum(x["scores"].get(k, False) for x in results) for k in KEYS}
    report = dict(
        engine="langsmith-local",
        modes=manifest["modes"],
        model=manifest["model"],
        observations=manifest["observations"],
        count=len(results),
        passed=sum(x["passed"] for x in results),
        totals=totals,
        silent_or_held=sum(
            by_label[x["case_id"]]["decision"] in ("silent", "hold")
            for x in results
            if x["case_id"] in by_label
        ),
        controls=negatives,
        controls_caught=all(n["caught"] for n in negatives),
        results=results,
        latency_measured=False,
    )
    (out / "evaluation.json").write_text(canonical(report))
    return report


def criteria(out):
    """Each notification criterion (A-I) and storage cleanup (S), side by side: the fixed cases scored above (expected
    values fixed from the replay), the tests that check it on their own, run here for both ledgers in a separate
    process, and what neither shows. A criterion with nothing run is not counted as passed."""
    import xml.etree.ElementTree as ET

    from .paths import ROOT
    from .quality import labels as sealed

    out = Path(out).resolve()
    rows = sealed("criteria")
    report = json.loads((out / "evaluation.json").read_text())
    # The sealed inventory also names Playwright and XCTest cases. Neither can
    # run under pytest. Keep them visible and unverified in this report.
    tests = sorted({
        t for r in rows for t in r["tests"] if t.partition("::")[0].endswith(".py")
    })
    ran = {}
    for backend in ("rust", "ref"):
        if not tests:
            ran[backend] = {}
            continue
        xml = out / f"criteria-{backend}.xml"
        xml.unlink(missing_ok=True)
        env = {
            k: v
            for k, v in os.environ.items()
            if not k.startswith(("LANGSMITH_", "LANGCHAIN_", "LOUNGE_REF"))
        }
        env.update(
            LANGSMITH_TRACING="false",
            **({"LOUNGE_REF": "1"} if backend == "ref" else {}),
        )
        subprocess.run(
            [
                sys.executable,
                "-m",
                "pytest",
                "-q",
                "-p",
                "no:cacheprovider",
                f"--junitxml={xml}",
                *tests,
            ],
            cwd=ROOT,
            env=env,
            check=False,
            stdout=subprocess.DEVNULL,
        )
        found = {}
        for case in ET.parse(xml).getroot().iter("testcase"):
            path = "tests/" + case.get("classname", "").split(".")[-1] + ".py"
            name = case.get("name", "").split("[")[0]
            bad = any(x.tag in ("failure", "error") for x in case)
            skipped = any(x.tag == "skipped" for x in case)
            found.setdefault((path, name), []).append(
                "failed" if bad else "skipped" if skipped else "passed"
            )
        ran[backend] = found

    def results(test, backend):
        path, _, name = test.partition("::")
        return [
            s
            for (p, n), ss in ran[backend].items()
            if p == path and (not name or n == name)
            for s in ss
        ]

    out_rows = []
    for r in rows:
        separate = [t for t in r["tests"] if t not in tests]
        selected = [t for t in r["tests"] if t in tests]
        per = {
            b: dict(
                passed=sum(s == "passed" for t in selected for s in results(t, b)),
                failed=sum(s == "failed" for t in selected for s in results(t, b)),
                skipped=sum(s == "skipped" for t in selected for s in results(t, b)),
                missing=[t for t in selected if not results(t, b)],
            )
            for b in ran
        }
        cases = [
            x
            for x in report["results"]
            if any(x["case_id"].startswith(p) for p in r["cases"])
        ]
        fixed = dict(count=len(cases), passed=sum(x["passed"] for x in cases))
        bad = (
            any(v["failed"] or v["missing"] for v in per.values())
            or fixed["passed"] != fixed["count"]
        )
        nothing = not selected and not cases
        out_rows.append(
            dict(
                id=r["id"],
                what=r["what"],
                fixed_cases=fixed,
                independent_tests=per,
                separate_tests=separate,
                unverified=r["unverified"],
                status="미검증"
                if nothing
                else "실패"
                if bad
                else "부분 검증"
                if r["unverified"] or separate or any(v["skipped"] for v in per.values())
                else "검증",
            )
        )
    (out / "criteria.json").write_text(canonical(out_rows))
    return out_rows


def run_local(out):
    """Fix the results in one process and score them in another; no network, no tracing, no key."""
    out = Path(out).resolve()
    env = {
        k: v
        for k, v in os.environ.items()
        if not k.startswith(("LANGSMITH_", "LANGCHAIN_"))
    }
    env.update(LANGSMITH_TRACING="false", LANGCHAIN_TRACING_V2="false")
    for step in ("freeze", "seal", "score", "criteria"):
        subprocess.run(
            [sys.executable, "-m", "lounge.evaluation", step, str(out)],
            env=env,
            check=True,
        )
    return json.loads((out / "evaluation.json").read_text())


if __name__ == "__main__":
    step, folder = sys.argv[1], sys.argv[2]
    if step == "freeze":
        print(canonical(freeze(folder)))
    elif step == "criteria":
        rows = criteria(folder)
        for r in rows:
            print(
                r["id"],
                r["status"],
                canonical(r["fixed_cases"]),
                canonical({b: v["passed"] for b, v in r["independent_tests"].items()}),
            )
        sys.exit(1 if any(r["status"] == "실패" for r in rows) else 0)
    elif step == "seal":
        print(canonical(seal(folder)["ledgers"]))
    elif step == "score":
        r = score(folder)
        print(
            canonical(
                {k: r[k] for k in ("count", "passed", "totals", "controls_caught")}
            )
        )
        sys.exit(0 if r["passed"] == r["count"] and r["controls_caught"] else 1)
    else:
        sys.exit(f"unknown step {step}")
