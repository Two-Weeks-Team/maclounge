"""Run the four MacLounge jobs locally. Publishing results is opt-in."""

import argparse
import concurrent.futures
import fcntl
import json
import os
from pathlib import Path
import subprocess
import tempfile

import check_team_preview

ROOT = Path(__file__).resolve().parents[1]
REPO = "Two-Weeks-Team/maclounge"
CONTEXT = "MacLounge / local CI"
JOBS = ("apps", "socket", "replay", "docker")
LOGS = Path.home() / ".local" / "state" / "maclounge-ci"


def output(*args, cwd=ROOT):
    return subprocess.check_output(args, cwd=cwd, text=True).strip()


def api(path, *args):
    return json.loads(output("gh", "api", f"repos/{REPO}/{path}", *args))


def status(sha, state, description, pr=None):
    url = f"https://github.com/{REPO}/" + (f"pull/{pr}" if pr else f"commit/{sha}")
    api(
        f"statuses/{sha}",
        "-f",
        f"state={state}",
        "-f",
        f"context={CONTEXT}",
        "-f",
        f"description={description}",
        "-f",
        f"target_url={url}",
    )


def preview_digest(sha, logs):
    try:
        return check_team_preview.verify_run(sha, logs / "preview")
    except (OSError, ValueError) as error:
        raise SystemExit(f"Missing or invalid team preview: {error}") from error


def success_description(digest):
    return f"Four jobs and two replays passed. Preview {digest}"


def job(name, sha, logs):
    log = logs / f"{name}.log"
    with log.open("w") as stream, tempfile.TemporaryDirectory(prefix="ml-ci-") as tmp:
        src = Path(tmp) / "src"
        try:

            def run(*cmd, cwd=ROOT, env=None):
                subprocess.run(
                    cmd,
                    cwd=cwd,
                    env=env,
                    check=True,
                    stdout=stream,
                    stderr=subprocess.STDOUT,
                )

            run("git", "clone", "--local", "--no-hardlinks", "--no-checkout", ROOT, src)
            run("git", "checkout", "--detach", sha, cwd=src)
            if output("git", "rev-parse", "HEAD", cwd=src) != sha or output(
                "git", "status", "--porcelain", cwd=src
            ):
                raise RuntimeError("Incorrect or dirty checkout")
            env = os.environ.copy()
            if name == "apps":
                env["MACLOUNGE_PREVIEW_AGENTCOTTAGE"] = str(
                    Path(env["MACLOUNGE_PREVIEW_AGENTCOTTAGE"]).resolve()
                )
                env["MACLOUNGE_PREVIEW_OUT"] = str(logs / "preview")
            run("bash", "Scripts/ci-job.sh", name, tmp, cwd=src, env=env)
            run("git", "diff", "--exit-code", "HEAD", cwd=src)
        except (OSError, RuntimeError, subprocess.CalledProcessError) as error:
            print(error, file=stream)
            return name, getattr(error, "returncode", 1)
    return name, 0


def run_all(publish):
    sha = output("git", "rev-parse", "HEAD")
    tree = output("git", "rev-parse", f"{sha}^{{tree}}")
    output(
        "git",
        "diff",
        "--exit-code",
        sha,
        "--",
        "Scripts/local-ci.py",
        "Scripts/ci-job.sh",
        "Scripts/check_team_preview.py",
    )
    logs = Path(tempfile.mkdtemp(prefix=f"{sha}-", dir=LOGS))
    print(logs, flush=True)
    if publish:
        status(
            sha,
            "pending",
            "Testing the native apps, socket, agent replay and Docker on macOS",
        )
    try:
        if not os.environ.get("MACLOUNGE_PREVIEW_AGENTCOTTAGE"):
            raise SystemExit(
                "Set MACLOUNGE_PREVIEW_AGENTCOTTAGE for the required replays"
            )
        with concurrent.futures.ThreadPoolExecutor(max_workers=len(JOBS)) as pool:
            jobs = dict(pool.map(lambda name: job(name, sha, logs), JOBS))
        result = dict(sha=sha, tree=tree, jobs=jobs)
        try:
            if any(jobs.values()):
                raise SystemExit(1)
            result["preview"] = preview_digest(sha, logs)
        finally:
            (logs / "result.json").write_text(json.dumps(result, indent=2))
            print(result)
    except BaseException:
        if publish:
            status(
                sha,
                "failure",
                "Local checks failed or were interrupted. Review the local logs.",
            )
        raise
    if publish:
        status(
            sha,
            "success",
            success_description(result["preview"]),
        )


def check_merge(pr, commit, main, result, latest):
    head = pr["head"]["sha"]
    if not (
        pr["merged"]
        and pr["base"]["ref"] == "main"
        and pr["merge_commit_sha"] == main == commit["sha"]
        and len(commit["parents"]) == 2
        and commit["parents"][1]["sha"] == head
        and result["sha"] == head
        and result["tree"] == commit["commit"]["tree"]["sha"]
        and result["jobs"] == dict.fromkeys(JOBS, 0)
        and result.get("preview")
        and latest
        and latest["state"] == "success"
        and latest["context"] == CONTEXT
        and latest.get("description") == success_description(result["preview"])
    ):
        raise SystemExit(
            "Merge verification refused. Run the full checks on the new revision."
        )
    return head


def verify_merge(number, directory):
    pr = api(f"pulls/{number}")
    head = pr["head"]["sha"]
    commit = api("commits/main")
    main = commit["sha"]
    result = json.loads((directory / "result.json").read_text())
    latest = next(
        (
            s
            for s in api(f"commits/{head}/status")["statuses"]
            if s["context"] == CONTEXT
        ),
        None,
    )
    check_merge(pr, commit, main, result, latest)
    if result["preview"] != preview_digest(head, directory):
        raise SystemExit("Preview does not match the published run.")
    if output("git", "rev-parse", f"{head}^{{tree}}") != result["tree"]:
        raise SystemExit("Local tree does not match the reported tree.")
    print(f"{main} matches tested head {head} from PR #{number}")
    status(
        main,
        "success",
        f"Identical tree to locally tested {head[:10]} (4 jobs, PR #{number})",
        number,
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument(
        "--publish",
        action="store_true",
        help="Report local job status on the pushed HEAD",
    )
    mode.add_argument(
        "--publish-merge",
        nargs=2,
        metavar=("PR", "LOG_DIR"),
        help="Report an identical merge tree using this machine's completed run",
    )
    args = parser.parse_args()
    os.umask(0o077)
    LOGS.mkdir(parents=True, exist_ok=True)
    with (LOGS / "lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if args.publish_merge:
            number, directory = args.publish_merge
            verify_merge(int(number), Path(directory))
        else:
            run_all(args.publish)


if __name__ == "__main__":
    main()
