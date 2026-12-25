"""Build a local source-preview record from two independent clean replays."""

import argparse
import hashlib
import json
import os
import re
import subprocess
import tarfile
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
AC = "5e0bce12bda8ce00d8de520525cc527b5ad1f63d"
HASHES = {
    "contracts/team-v1.json": "de322856d9c2dca9e42203c8cba4cc9b34300d49685c540d34e0b8cfb6923213",
    "contracts/handoff-v1.json": "e98e5b4423e7ca93e88fbfc5cb54e791ea0a8a8d9d96304e179bfe25b8bb0a64",
    "fixtures/team-v1.json": "7f595cd133aabdf9b0ae8f5c6553893ff71d26ddde7da765e9745799168ebffc",
    "fixtures/deadline-v1.json": "ce63cd503aee3893b20aa09b8ddb9277fde2cae1c1a06a93cb5337578f809adc",
    "fixtures/skill-checklist-v1.json": "2d80a6f88042a01bafe1346f210160fc9f701d78cda93e859ffe29b713711a72",
}
SWIFT_TESTS = [
    "TeamCaseTests testRevisionDisplay",
    "TeamCaseTests testWireCompatibility",
    "TeamHandoffTests testHandoffPreview",
    "TeamHandoffTests testHandoffBindings",
    "TeamHandoffTests testHandoffSampleRejectsDuplicateKeys",
    "TeamHandoffTests testHandoffSampleRequiresPacketFields",
]
RUST_TESTS = [
    "deadline_fixture",
    "independent_readback",
    "owner_receipts_survive_executor_handoff",
    "packet_distinguishes_readback_and_cost",
    "transfer_snapshot_preserves_later_closure",
    "packet_holds_multiple_unfinished_executions",
    "skill_boundary",
]
SWIFT = ["swift", "test", "-j", "4", "--filter", "TeamCaseTests|TeamHandoffTests"]
RUST = [
    "cargo",
    "test",
    "--locked",
    "--target-dir",
    "target",
    "--test",
    "deadline_fixture",
    "--test",
    "team_execution",
    "--test",
    "team_handoff",
    "--test",
    "team_skill",
    "--",
    "--show-output",
    "--exact",
    *RUST_TESTS,
]


def require(ok, message):
    if not ok:
        raise ValueError(message)


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def check_checklist(view, items):
    """Check the consecutive SwiftUI labels immediately above the load button."""
    result = view.rpartition("case .result:")[2].rpartition(
        "if !room.alex.checklist {"
    )[0]
    labels = []
    for line in reversed(result.rstrip().splitlines()):
        match = re.fullmatch(r'Text\("([^"]*)"\)', line.strip())
        if not match:
            break
        labels.append(match[1])
    require(
        labels and labels[::-1] == items, "Practice checklist text or order differs"
    )


def revisions(ml, ac):
    require(
        re.fullmatch("[0-9a-f]{40}", ml) and ac == AC, "Both exact commits are required"
    )


def evidence(swift, rust, deadline):
    require(digest(deadline) == HASHES["fixtures/deadline-v1.json"], "Changed due-01")
    for case in SWIFT_TESTS:
        require(f".{case}]' passed (" in swift, f"Missing Swift pass for {case}")
    lines = rust.splitlines()
    for case in RUST_TESTS:
        require(f"test {case} ... ok" in lines, f"Missing Rust pass for {case}")

    # This exact AC05 test prints the owner receipts before and during the offer,
    # then asserts equality again after acceptance, including a replay.
    prefix = "verified true before "
    records = [line.removeprefix(prefix) for line in lines if line.startswith(prefix)]
    require(len(records) == 1, "Expected one independent readback")
    before, after = map(json.loads, records[0].split(" after offer "))
    verify_receipt(before)
    verify_receipt(after)
    require(before == after, "Receipt changed on handoff")
    dates = [r["deadline"] for r in json.loads(deadline.read_bytes())["revisions"]]
    return {"deadline": dates, "readback": before}


def verify_receipt(reply):
    require(
        isinstance(reply, dict)
        and reply.get("status") == "verified"
        and reply.get("replay") is False,
        "Missing verified result",
    )
    start, effect = reply.get("start"), reply.get("effect")
    require(
        isinstance(start, dict)
        and isinstance(effect, dict)
        and start.get("execution_id") == effect.get("execution_id") == "team:op-1"
        and effect.get("observer") == "audit"
        and type(start.get("started_at")) is int
        and type(effect.get("observed_at")) is int
        and 0 <= start["started_at"] <= effect["observed_at"],
        "Wrong readback",
    )


def manifest(ml, ac, hashes, proofs):
    revisions(ml, ac)
    require(hashes == HASHES, "Missing or changed contract or fixture")
    require(
        len(proofs) == 2 and proofs[0] == proofs[1], "Replays differ or are missing"
    )
    for proof in proofs:
        verify_receipt(proof.get("readback"))
        require(
            proof.get("deadline") == ["2026-12-22", "2026-12-27"], "Missing correction"
        )
    return {
        "scope": "local synthetic source preview",
        "runs": 2,
        "maclounge": ml,
        "agentcottage": ac,
        "sha256": hashes,
        "commands": {"maclounge": SWIFT, "agentcottage": RUST},
        "passed": {"maclounge": SWIFT_TESTS, "agentcottage": RUST_TESTS},
        "deadline": proofs[0]["deadline"],
        "readback": proofs[0]["readback"],
    }


def repo_env():
    """Keep the caller's Git worktree and object database out of other checkouts."""
    env = os.environ.copy()
    names = subprocess.check_output(["git", "rev-parse", "--local-env-vars"], text=True)
    for name in names.splitlines():
        env.pop(name, None)
    # A local refs/replace must never change the contents of a pinned commit.
    env["GIT_NO_REPLACE_OBJECTS"] = "1"
    return env


def head(repo):
    return subprocess.check_output(
        ["git", "rev-parse", "HEAD"], cwd=repo, env=repo_env(), text=True
    ).strip()


def export(repo, sha, folder):
    # Export objects, never copy a working directory or its build products.
    archive = folder.with_suffix(".tar")
    subprocess.run(
        ["git", "archive", "--format=tar", "-o", archive, sha],
        cwd=repo,
        env=repo_env(),
        check=True,
    )
    with tarfile.open(archive) as source:
        source.extractall(folder, filter="data")


def run(command, folder, log):
    env = dict(repo_env(), LANGCHAIN_TRACING_V2="false", LANGSMITH_TRACING="false")
    for name in (
        "CARGO_TARGET_DIR",
        "CARGO_BUILD_TARGET_DIR",
        "SWIFTPM_BUILD_DIR",
        "LOUNGE_REF",
        "LOUNGE_MODEL",
        "LOUNGE_MODEL_ROUTES",
        "LOUNGE_LIVE_DECISION",
        "OPENAI_API_KEY",
        "ANTHROPIC_API_KEY",
        "LANGSMITH_API_KEY",
        "LANGCHAIN_API_KEY",
        "GH_TOKEN",
        "GITHUB_TOKEN",
    ):
        env.pop(name, None)
    env["LOUNGE_HOME"] = str(folder.parent / "practice-home")
    if command[0] == "cargo":
        # Keep intermediate locks separate even when the host redirects both paths.
        env["CARGO_BUILD_BUILD_DIR"] = str(folder / "target" / "intermediate")
    with log.open("xb") as stream:
        subprocess.run(
            command,
            cwd=folder,
            stdout=stream,
            stderr=subprocess.STDOUT,
            env=env,
            check=True,
            timeout=1500,
        )
    return log.read_text()


def verify_run(ml, out):
    """Reconstruct the record from this run's logs before publishing or merging."""
    proofs = []
    hashes = {}
    for n in (1, 2):
        logs = []
        for name in (f"swift-{n}.log", f"rust-{n}.log"):
            data = (out / name).read_bytes()
            hashes[name] = hashlib.sha256(data).hexdigest()
            logs.append(data.decode())
        proofs.append(evidence(*logs, ROOT / "lounge/fixtures/team/deadline-v1.json"))
    expected = manifest(ml, AC, HASHES, proofs)
    expected["log_sha256"] = hashes
    data = (out / "preview-manifest.json").read_bytes()
    require(
        json.loads(data) == expected, "Preview differs from the tested pair or logs"
    )
    return hashlib.sha256(data).hexdigest()


def build(ml, ac, repo, out):
    revisions(ml, ac)
    require(head(ROOT) == ml, "Check out the requested MacLounge commit first")
    out.mkdir(mode=0o700)
    proofs = []
    for n in (1, 2):
        with tempfile.TemporaryDirectory() as scratch:
            mac, cottage = Path(scratch) / "ml", Path(scratch) / "ac"
            export(ROOT, ml, mac)
            export(repo, ac, cottage)
            require(
                digest(Path(__file__)) == digest(mac / "Scripts/check_team_preview.py"),
                "Preview script differs from the selected commit",
            )
            hashes = {name: digest(cottage / name) for name in HASHES}
            require(hashes == HASHES, "Incompatible AgentCottage inputs")
            checklist = json.loads(
                (cottage / "fixtures/skill-checklist-v1.json").read_bytes()
            )
            check_checklist(
                (mac / "Sources/MacLoungeKit/FirstAssignment.swift").read_text(),
                checklist["items"],
            )
            fixtures = mac / "lounge/fixtures/team"
            for name in ("team-v1.json", "deadline-v1.json"):
                require(
                    digest(fixtures / name) == hashes["fixtures/" + name],
                    "Fixture mismatch",
                )
            swift = run(SWIFT, mac, out / f"swift-{n}.log")
            rust = run(RUST, cottage, out / f"rust-{n}.log")
            proofs.append(evidence(swift, rust, fixtures / "deadline-v1.json"))
            print(f"Replay {n} passed", flush=True)
    result = manifest(ml, ac, hashes, proofs)
    result["log_sha256"] = {
        name: digest(out / name)
        for name in ("swift-1.log", "swift-2.log", "rust-1.log", "rust-2.log")
    }
    pending = out / "preview-manifest.tmp"
    pending.write_text(json.dumps(result, indent=2, sort_keys=True) + "\n")
    pending.rename(out / "preview-manifest.json")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--maclounge-sha", required=True)
    parser.add_argument("--agentcottage-sha", required=True)
    parser.add_argument("--agentcottage", required=True, type=Path)
    parser.add_argument("--out", required=True, type=Path)
    args = parser.parse_args()
    try:
        build(args.maclounge_sha, args.agentcottage_sha, args.agentcottage, args.out)
    except (OSError, ValueError, subprocess.SubprocessError, tarfile.TarError) as error:
        parser.exit(2, f"Preview blocked. {error}\n")
