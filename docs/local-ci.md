# Local CI for MacLounge

[Project overview](../README.md) · [Main commit checks](https://github.com/Two-Weeks-Team/maclounge/commits/main/)

A maintainer runs the suite on a trusted Mac. No GitHub-hosted runner or persistent self-hosted runner is needed. The two Actions workflows remain available for manual dispatch. Pushes and pull requests do not start them. An untested commit has no local success status.

## Run the suite

Use a Mac with Xcode, XcodeGen, an iPhone 16 simulator runtime, Homebrew Python 3.14 for storage tests, Python 3.12, Node 22.12 or newer in the 22 series, npm, Rust stable with rustfmt, and Docker. Set `CI_IOS_RUNTIME` to an installed runtime identifier if you use a version other than `com.apple.CoreSimulator.SimRuntime.iOS-27-2`. Use `xcrun simctl list runtimes` to find it. Leave port 7788 free. Prepare the [AgentCottage checkout](team-preview.en.md) with the pinned AC05 commit for the two required replays.

Review the code before running it. A clean checkout isolates build files but still runs native code with your account permissions. Never run an untrusted fork on a personal Mac. Use a trusted checkout at the exact commit to test. Uncommitted project changes are outside the run.

```sh
git rev-parse HEAD
MACLOUNGE_PREVIEW_AGENTCOTTAGE=../agentcottage python3.12 Scripts/local-ci.py
```

The script prints a private log directory under `~/.local/state/maclounge-ci/`. It runs one clean checkout per job. The process waits for all four and exits unsuccessfully if any job fails. Network access is needed to install dependencies. The final Docker demo runs without networking. No live model key is required.

| Job | Checks |
| --- | --- |
| apps | English UI check, release tests, Swift package tests, Mac and iOS builds and iPhone UI suite on a temporary simulator |
| socket | Swift bridge with both local ledger implementations, including reconnect and duplicate checks |
| replay | Rust tests, Python tests, browser tests, synthetic evaluation and local LangSmith evaluation |
| docker | Build from the pinned Dockerfile and validate the offline export |

See [the worker commands](../Scripts/ci-job.sh). Some tests require optional fixtures or integrations. Check individual logs for skips. The script removes its temporary checkouts, simulator and image tag on normal exit. It keeps the logs and a `result.json` summary. Each full run writes its own `preview/` directory inside the log directory. Keep the manifest and all four replay logs there through merge verification. A missing checkout or skipped replay prevents a successful run. Keep raw logs local. They can contain paths and test data.

## Report a result on GitHub

Maintainers with GitHub CLI access to `Two-Weeks-Team/maclounge` can push the reviewed branch and run the following command instead of the local-only invocation.

```sh
MACLOUNGE_PREVIEW_AGENTCOTTAGE=../agentcottage python3.12 Scripts/local-ci.py --publish
```

This sets the `MacLounge / local CI` commit status on the pushed HEAD. It starts pending and reports success only after all four jobs pass. A failed check reports failure. If connectivity is lost or the process is killed, inspect the logs and rerun the checks to replace a stale pending status.

After review and a two-parent merge, keep the tested checkout and its log directory. Substitute the PR number and the directory printed by the successful run.

```sh
python3.12 Scripts/local-ci.py --publish-merge PR_NUMBER LOG_DIR
```

The verifier requires a merged PR into main, the current main tip as its merge commit, the tested head as the second parent, a successful GitHub status for that head, four successful local job results and matching Git trees. The verifier reconstructs the preview from both pairs of logs and checks its digest against the recorded result and the latest success status for that head. The resulting status explicitly identifies the tested revision. If any check fails, run the suite on the new main commit instead. These commands do not merge PRs, change billing, install a background service or automatically run contributor code.
