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

## Compare both ledgers and share only a summary

**English.** From the repository root, activate the environment above and run the following block. If you are still in `lounge/`, run `cd ..` first. Use a new destination each time. Both checks must print the same counts and the comparison must end with `differences=0`.

**한국어.** 앞에서 준비한 가상환경을 켠 뒤 저장소 루트에서 아래 명령을 실행합니다. 아직 `lounge/` 안에 있다면 먼저 `cd ..`로 돌아갑니다. 실행할 때마다 새 폴더를 사용합니다. 두 검사 결과가 각각 27행, 사건 18건, 모의 영수증 2건이고 마지막 비교 결과가 `differences=0`인지 확인합니다.

```sh
. .venv/bin/activate
work="$(mktemp -d)"
python Scripts/replay_team.py --out "$work/demo" &&
python Scripts/replay_team.py --check "$work/demo" &&
python -m lounge.team_export "$work/demo/rust/runs.jsonl"
```

`--out` runs the existing synthetic demo twice, once on Rust and once on the Python reference ledger. Use a new directory for each run. `--check` reads a previous run. Keep the databases and mock files beside the exports. If a check fails, preserve that directory privately and verify the files belong to the same run.

Each ledger must match its own export, including the ordered messages for each event. The two runs can emit different numbers of state updates. The comparison across runs covers decisions, effects, draft types and hashes, and graph definitions. It ignores generated identifiers, timestamps and local paths.

각 원장은 사건별 메시지 순서까지 자체 내보내기와 일치해야 합니다. 두 원장 사이에는 상태 알림 수가 다를 수 있습니다. 결정과 효과, 초안 종류와 해시, 흐름 정의를 대조합니다. 재검사에 실패하면 기존 폴더를 비공개로 보존하고 같은 실행의 자료인지 확인합니다.

The separate [due-01 file](../lounge/fixtures/team/deadline-v1.json) is a byte-for-byte copy of the [AC01 fixture](https://github.com/Two-Weeks-Team/agentcottage/blob/b04e760e354dd6c60161e1166a49d24420bd936a/fixtures/deadline-v1.json). Only its [pinned SHA-256](https://github.com/Two-Weeks-Team/agentcottage/blob/b04e760e354dd6c60161e1166a49d24420bd936a/tests/fixtures/deadline-v1.sha256) is checked here. The two mock receipts belong to the existing demo. No team task runs.

Share only the final JSON after checking it. `count` is the total number of receipts. `outcome` is `mock_receipts` when every receipt is a finished mock, `no_receipts` when there are none, and `unconfirmed` otherwise. `build` comes from the installed Lounge package. This summary cannot prove parity or real delivery. An unknown export format stops the command without a report.

**공유 예시.** 마지막 JSON만 확인해 공유합니다. 아래 예시의 2건은 기존 시연의 모의 영수증입니다. 별도 납기 자료는 해시만 검사합니다. 요약은 원장 일치나 실제 전송을 증명하지 않습니다. 알 수 없는 형식은 요약하지 않습니다. 원본 대화, 파일 경로, 기기 이름, 연락처가 들어갈 수 있는 원본 로그는 공유하지 마세요.

```json
{"schema": "lounge.summary.v1", "outcome": "mock_receipts", "count": 2, "build": "0.1.0"}
```

## Check USB on a physical iPhone

Use an isolated test installation with development signing, a trusted phone in Developer Mode and a data cable. Do not overwrite a personal installation, remove an existing registration or run registration UI tests on your own phone. If you lack a separate environment or access, mark the step untested.

1. Follow [Build and connect](../README.md#build-and-connect) steps 1–3. Run MacLoungeMac on the Mac and MacLoungePhone on the iPhone from the same revision.
2. Keep the phone unlocked. Tap **Show Registration Code**, select the USB device on the Mac, enter the code privately and click **Register**.
3. On the iPhone, tap the cable icon with the checkmark. Check **Connected via USB** in **Connection Help** and on the Mac. Tap **Done** to return to the room. Confirm that the Mac reading count advances and that the phone receives fresh readings several seconds apart. Record the build and OS versions, route, elapsed time and number of updates. If updates pause, use **Connection Help** and check the cable and foreground state. Do not reset the pairing to hide a failure.

Same-network Wi-Fi fallback is optional and requires local network access. Record physical cable removal and Wi-Fi recovery separately. A simulator or a mock Mac cannot establish physical USB connectivity.

## Which build did you check?

[Hackathon Build 153](../README.md#hackathon-contribution) is an earlier submission. Identify new development builds by their own commit and build number. A successful replay or USB check leaves the [roadmap](ROADMAP.md) checks for M3 clean installation and distribution, M4 external networking and M5 recommendation permissions open.
