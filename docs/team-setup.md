# MacLounge contributor setup

Choose the synthetic replay to test the agent. Use a separate Mac and iPhone test environment to check USB registration. Neither path needs a live model or personal documents.

| Component | Version | Where it applies |
| --- | --- | --- |
| macOS | 14.0 | Minimum for the Mac app |
| iOS | 17.0 | Minimum for the iPhone app |
| Swift tools | 5.10 | Package manifest. Install Xcode and XcodeGen for the apps |
| Python | 3.12 | Reproduce the replay with this version. The package minimum is 3.11 |
| Rust | stable | Build the native ledger and its Python binding |
| Node.js | 22.12+ | Use the 22.x series with npm for the same Canvas build as local CI |

Check [the app targets](../project.yml), [Swift package](../Package.swift), [Python package](../lounge/pyproject.toml) and [CI prerequisites](local-ci.md) when updating this table.

## Replay without a phone

On macOS or Linux, use a fresh checkout. Follow the first shell block in [Run without a key](../lounge/README.md#run-without-a-key) in a new terminal. Installing the locked dependencies needs network access. Leave the virtual environment active and stay in `lounge/`. Check that `lounge doctor` reports the Rust backend. If it reports the reference backend, unset `LOUNGE_REF` and rebuild the binding with the documented maturin command.

The following commands use only synthetic inputs. No account, API key, device registration or access to your files is required. Keep tracing off. The output directories contain raw synthetic data and are for local use only.

```sh
unset LOUNGE_REF LOUNGE_LIVE_DECISION LOUNGE_MODEL
export LANGSMITH_TRACING=false LANGCHAIN_TRACING_V2=false
work="$(mktemp -d)"
LOUNGE_HOME="$work/rust-home" lounge run --replay --fixtures demo --out "$work/rust"
python tests/check_export.py "$work/rust/runs.jsonl"
LOUNGE_HOME="$work/ref-home" LOUNGE_REF=1 lounge run --replay --fixtures demo --out "$work/ref"
python tests/check_export.py "$work/ref/runs.jsonl"
```

Expect **27 records, 18 events and 2 mock receipts** from each checker. Stop if either command fails. Save the failing step and retry in a new directory. The mock effects stay on disk. No email is sent. The joint execution protocol remains disabled.

## Check USB on a physical iPhone

Use an isolated test installation with development signing, a trusted phone in Developer Mode and a data cable. Do not overwrite a personal installation, remove an existing registration or run registration UI tests on your own phone. If you lack a separate environment or access, mark the step untested.

1. Follow [Build and connect](../README.md#build-and-connect) steps 1–3. Run MacLoungeMac on the Mac and MacLoungePhone on the iPhone from the same revision.
2. Keep the phone unlocked. Tap **Show Registration Code**, select the USB device on the Mac, enter the code privately and click **Register**.
3. Check **Connected via USB** on both screens. Confirm that the Mac reading count advances and that the phone receives fresh readings several seconds apart. Record the build and OS versions, route, elapsed time and number of updates. If updates pause, use **Connection Help** and check the cable and foreground state. Do not reset the pairing to hide a failure.

Same-network Wi-Fi fallback is optional and requires local network access. Record physical cable removal and Wi-Fi recovery separately. A simulator or a mock Mac cannot establish physical USB connectivity.

## Which build did you check?

[Hackathon Build 153](../README.md#hackathon-contribution) is an earlier submission. Identify new development builds by their own commit and build number. A successful replay or USB check leaves the [roadmap](ROADMAP.md) checks for M3 clean installation and distribution, M4 external networking and M5 recommendation permissions open.
