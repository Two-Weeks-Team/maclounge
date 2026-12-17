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


def observe(c, case_id, ledger, eid, mode="replay"):
    """One judged event as an Observation. Latency is not measured on a replay clock and stays None."""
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
    return dict(
        case_id=case_id,
        mode=mode,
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
    text = "".join(canonical(r) + "\n" for r in found)
    (out / "observations.jsonl").write_text(text)
    manifest = dict(
        mode="replay",
        model=expected_model(),
        count=len(found),
        observations=sha(text),
        fields=list(FIELDS),
        scenes_passed=all(r["passed"] for r in rows),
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


def check_answers(obs, L):
    """Every call in the observation is the ledger's own call for that event, answered once with the ledger's answer."""
    held = {}
    for e, r in L["tool_rows"]:
        if e == obs["event"] and r.get("phase") in ("call", "return"):
            held.setdefault((r.get("phase"), r.get("tool_call_id")), []).append(r)
    calls = calls_of(obs["messages"])
    if [k["name"] for k in calls] != obs["tools"]:
        return False, "tools differ from the messages"
    ledger_calls = [r for (p, _), rs in held.items() if p == "call" for r in rs]
    if len(ledger_calls) != len(calls):
        return False, "call count differs from the ledger"
    for k in calls:
        call = held.get(("call", k["id"]), [])
        back = held.get(("return", k["id"]), [])
        if (
            len(call) != 1
            or call[0]["name"] != k["name"]
            or call[0]["args_hash"] != k["args"].get("args_hash")
        ):
            return False, f"call {k['name']} is not the ledger's"
        if k["answers"] > 1 or len(back) > 1:
            return False, f"{k['name']} answered twice"
        if back and k["answer"] is None:
            return False, f"{k['name']} answer dropped"
        if k["answer"] is not None and (
            not back
            or back[0]["status"] != k["answer"].get("status")
            or back[0].get("result_hash") != k["answer"].get("result_hash")
        ):
            return False, f"{k['name']} answer is not the ledger's"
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


def evaluators(root, ledgers):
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


def evaluate_rows(rows, labels, root):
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
        evaluators=evaluators(Path(root), ledgers),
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
    return out


def score(out):
    """Second process: read out/ and score it. Writes out/evaluation.json and returns it."""
    from .quality import labels as sealed

    out = Path(out).resolve()
    manifest, rows = load(out)
    labels = sealed("trajectories")
    results = evaluate_rows(rows, labels, out / "scenes")
    ctl = controls(rows)
    by_label = {x["case_id"]: x for x in labels}
    ctl_labels = [dict(by_label[case], case_id=r["case_id"]) for r, case, _ in ctl]
    ctl_scores = {
        x["case_id"]: x
        for x in evaluate_rows([r for r, _, _ in ctl], ctl_labels, out / "scenes")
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
        mode=manifest["mode"],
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


def run_local(out):
    """Fix the results in one process and score them in another; no network, no tracing, no key."""
    out = Path(out).resolve()
    env = {
        k: v
        for k, v in os.environ.items()
        if not k.startswith(("LANGSMITH_", "LANGCHAIN_"))
    }
    env.update(LANGSMITH_TRACING="false", LANGCHAIN_TRACING_V2="false")
    for step in ("freeze", "seal", "score"):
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
