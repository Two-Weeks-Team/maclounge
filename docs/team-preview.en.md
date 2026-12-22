# Reproduce a deadline correction and handoff

[한국어](team-preview.md) · [Practice room](first-assignment.md) · [Compatibility](team-compatibility.md)

The walkthrough uses synthetic local ledgers. It needs no device registration, model key, local network permission or personal document.

## Prepare both sources

Use macOS with Git, Xcode and Swift, Python 3.12, Rust 1.95.0 and Cargo. Place [MacLounge](https://github.com/Two-Weeks-Team/maclounge) beside [AgentCottage](https://github.com/Two-Weeks-Team/agentcottage). Check out the MacLounge commit containing this guide. The adjacent `agentcottage` clone must contain the [AC05 merge](https://github.com/Two-Weeks-Team/agentcottage/commit/5e0bce12bda8ce00d8de520525cc527b5ad1f63d). Fetch that commit first if the clone is shallow. The first build may download locked dependencies.

Run this from the MacLounge root. Pass the exact MacLounge SHA at build time. Both exports use committed files and exclude working edits and prior build products.

```sh
ml=$(git rev-parse HEAD)
ac=5e0bce12bda8ce00d8de520525cc527b5ad1f63d
out=$(mktemp -d)
python3.12 -B Scripts/check_team_preview.py --maclounge-sha "$ml" \
  --agentcottage ../agentcottage --agentcottage-sha "$ac" --out "$out/run"
cat "$out/run/preview-manifest.json"
```

Run `MACLOUNGE_PREVIEW_AGENTCOTTAGE=../agentcottage python3.12 -B -m unittest discover -s Tests/Release -p test_team_preview.py -v` for the two-repository test. Omitting the path runs the guard checks and skips the two actual builds. Each run stores Rust build products in its own temporary checkout under `target`. The full [local CI run](local-ci.md) requires this checkout. Keep its `preview/` directory and four logs until merge verification finishes.

## Read the results

1. Check `deadline` for case `due-01`. Revision 1 says 2026-12-22 and revision 2 says 2026-12-27. Swift’s `testRevisionDisplay` ignores a late revision 1 and removes the text on revocation. The deadline fixture still awaits a decision and has zero effects.
2. In the separate document test, compare `readback.start.execution_id` with `readback.effect.execution_id`. Both should be `team:op-1` with observer `audit`. Compare `verified false before` and `verified true before` in `rust-1.log`. A started execution stays `unknown` until independent readback. The test checks that acceptance preserves the existing receipts.
3. Find `packet` in that log. Its `open_items` describe the offer. Independent readback and cost settlement can both be pending. Consult `execution_status` for current values. In `swift-1.log`, `testHandoffPreview` rejects acceptance from a stale view. Acceptance grants no inherited approval or repeat execution.
4. In both copies the verifier checks the checklist labels and their order in `FirstAssignment.swift` against the AC05 fixture `skill-checklist-v1.json` by inspecting the source. Check that `runs` is 2. The manifest appears only after both fresh exports agree. Use a new output directory for each invocation. On failure retain the logs and check both commits, contract hashes, selected tests and readback evidence.

The verifier runs Swift display tests and Rust ledger tests separately. For the interactive exercise, open **Practice room** from Lounge on Mac or the registration or Mac Agent screen on iPhone. Pick **Practice offline** and assign the schedule review to Alex. Verify that review is pending and Blair has no assignment. Close to reset. Declining a handoff stops the local preview. Only the authenticated successor can accept through the AC05 local API. Remote handoff, enabling team execution by default and public release are outside this exercise. To clean up, remove only the generated output. Reconcile any existing uncertain work in its original ledger.
