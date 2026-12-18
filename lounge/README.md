# 라운지 · MacLounge #32

[실사용 검증과 이전 기록](H5.md)에서 선행 실기기 시험과 실모델 기준선을 확인할 수 있습니다.

[후속 검토 안내](REVIEW.md)에 Docker 재현, Swift 소켓 시험, 선택적 읽기 연동과 독립 평가자용 자료 준비 방법을 정리했습니다.

읽은 문서와 회의의 근거를 찾아 초안을 만들고, 집중 중에는 급하지 않은 카드를 보류합니다. 사내 회의의 후속 메일을 반복해서 거절하면 메모로 바꾸는 흐름을 제안합니다. **현재 재현 범위는 합성 입력과 모의 실행입니다.** [검증 기록](EVIDENCE.md)에 버전, 결과와 미검증 항목을 구분했습니다.

## 키 없이 실행하기

저장소 루트에서 시작합니다. macOS 또는 Linux, Python 3.12, Rust stable, Node 22.12 이상을 사용합니다. 의존성 설치에는 인터넷이 필요합니다. 아래 세 명령 묶음은 같은 셸에서 실행합니다.

```sh
python3.12 -m venv .venv
unset CONDA_PREFIX
. .venv/bin/activate
export LANGSMITH_TRACING=false LANGCHAIN_TRACING_V2=false
export LOUNGE_HOME="$(mktemp -d)"
cd lounge
python -m pip install 'maturin>=1.8,<2' pytest
(cd canvas && npm ci && npm run build)
maturin develop --locked
cargo build --locked -p cottaged
export PATH="$PWD/target/debug:$PATH"
lounge init --preset 1
lounge doctor
```

```sh
work="$(mktemp -d)"
lounge run --replay --fixtures meeting --out "$work/meeting"
lounge run --replay --fixtures demo --out "$work/demo"
python tests/check_export.py "$work/demo/runs.jsonl"
LOUNGE_REF=1 lounge run --replay --fixtures demo --out "$work/reference"
python tests/check_export.py "$work/reference/runs.jsonl"
lounge eval --out "$work/eval"
cat "$work/eval/metrics.json"
```

각 fixture는 출력 경로 아래 새 임시 DB에 기록하고 `runs.jsonl`을 내보냅니다. 다시 실행할 때는 새 경로를 쓰세요. 별도의 `LOUNGE_HOME`에 저장되는 상시 서비스와 데이터가 섞이지 않습니다. 출력에는 원문과 인자가 들어갈 수 있으므로 합성 예시만 공유하세요.

- `meeting`은 지난 상태, 일정과 메일을 조회해 근거가 있는 판정과 초안을 만들고 사용자 승인을 모의합니다. 시험 시계를 승인 11초 뒤로 옮겨 파일 하나만 생성합니다.
- `demo`는 문서 120초와 재방문, 회의 전후, 집중과 하루 보고, 질문과 침묵을 거칩니다. 사내 회의 메일을 세 번 거절한 뒤 밤과 아침을 모의합니다. 회의 초안 9건 중 7건이 바뀌는 전후 경로를 검토하고 승인합니다. 다음 회의의 메모와 되돌린 뒤의 이메일 초안을 비교합니다. 총 18개 이벤트와 흐름 이력 등 27줄, 모의 영수증 2건이 기대값입니다.
- `eval`은 [봉인한 합성 기대값](quality/SEALED)과 대조합니다. 판정 120건, 프로필별 같은 문서 20건씩, 개선 20건과 별도 스트레스 사례를 다룹니다. 개선 시험 12건은 모두 제안 보류가 정답입니다. 독립 평가자의 판정, 실제 성공률, 절약 시간이나 모델 속도를 나타내지 않습니다.

## 알림 판단 기준선

[해커톤 요건과 기술별 인수표](../docs/superpowers/plans/2026-12-16-lounge-hackathon.md)에서 H0~H5와 T01~T10의 선후 관계를 확인하세요. [11개 기술의 구현 순서](../docs/superpowers/plans/2026-12-16-lounge-langchain.md)와 [LangSmith 로컬 분리 평가](EVIDENCE.md#langsmith-로컬-분리-평가)를 함께 확인하세요. 분리 평가는 개발 중인 방식의 검증입니다. 아래 명령은 기존 합성 재생을 실행합니다.

[알림 판단 구현·수용 기준](../docs/superpowers/plans/2026-12-16-lounge-notifications.md)의 A~I는 순서대로 검증합니다. [기준선의 반례와 결과](EVIDENCE.md)는 별도로 기록했습니다. 위 설치를 마친 뒤 `lounge/`에서 합성 데이터로 실행합니다. 기존 시험만으로 추가 반례가 해소됐다고 판정할 수 없습니다.

```sh
(
  set -e
  unset LOUNGE_LIVE_DECISION LOUNGE_MODEL
  export LOUNGE_HOME="$(mktemp -d)"
  LOUNGE_REF=1 python -m pytest -p no:cacheprovider -q -rs tests/test_revisions.py tests/test_attention.py tests/test_dates.py tests/test_claims.py::test_every_scene_passes_and_checks tests/test_rooms.py::test_the_rule_picks_chatgpt_by_default_and_never_falls_back tests/test_live_decision.py
  LOUNGE_REF=1 lounge scenes --out "$LOUNGE_HOME/ref"
  env -u LOUNGE_REF lounge scenes --out "$LOUNGE_HOME/rust"
)
```

실시간 판단은 [모델 경로](python/lounge/model_route.py)를 먼저 정합니다.
- 일상 변경은 경량 경로를 씁니다.
- 검토·첨부·링크·이미지가 있으면 정밀 경로를 씁니다.
- 경량 경로가 정보 부족이나 충돌로 판단하지 못하면, 같은 공급자 안에서 정밀 경로로 한 번만 승격합니다.

경로는 다음 환경 변수로 정합니다.
- `LOUNGE_MODEL_ROUTES`: `{"light": "...", "precise": "..."}` 형식입니다. 없으면 두 경로 모두 `LOUNGE_MODEL`을 씁니다.
- `LOUNGE_MODEL_COSTS`: 모델별 확인된 호출당 가격입니다. 기기 안 모델(apple, ollama)은 0으로 봅니다.
- `LOUNGE_MODEL_BUDGET`: `{"calls": n, "input_bytes": n}` 형식의 하루 한도입니다.

연결할 수 없거나, 가격이 확인되지 않았거나, 한도를 넘으면 아무 모델도 부르지 않습니다. 이때는 수동 대안과 함께 보류합니다.

실모델 시험을 건너뛴 수와 재생 통과 수를 구분합니다. 장면 결과는 수신처를 모의한 기록입니다. 새 기능의 검증 방법은 위 기준표와 아래 전체 시험을 함께 사용합니다.

## 검증과 자료 재생성

```sh
cargo fmt --check
cargo test --workspace --locked
LOUNGE_KILLS=100 python -m pytest -qs
LOUNGE_REF=1 python -m pytest -q tests/test_expression.py
(cd quality && shasum -a 256 -c SEALED)
(cd canvas && npx playwright install chromium && bash check.sh)
(cd canvas && node materials.mjs "$work/demo" "$work/eval" "$work/materials" "$(git rev-parse HEAD)")
```

마지막 명령에는 FFmpeg, 한글 글꼴과 이전 단계의 Playwright 캡처가 필요합니다. 소스 ZIP에서는 Git 명령 부분을 ZIP 주석의 커밋 ID로 대체합니다. 출력은 편집 가능한 HTML, PDF 10쪽, 자막으로 설명하는 무음 MP4입니다. 등록 팀명은 ComBba입니다. 설명서 9쪽은 합성 재생과 별도 실모델 기준선 결과를 구분합니다. PDF만 생성하려면 마지막 명령의 커밋 ID 뒤에 `--guide-only`를 붙입니다. HTML 기반 설명 영상과 실제 앱 조작 녹화는 별개입니다.

정책 미리보기와 PDF 읽기는 격리된 작업으로 실행합니다. macOS는 기본 제공 `sandbox-exec`를 씁니다. Linux와 컨테이너는 커널의 Landlock과 seccomp를 씁니다. 별도 권한이나 호스트 설정 변경은 필요 없습니다. 작업은 시스템 라이브러리, 인터프리터와 그것이 연결하는 공유 라이브러리 폴더, 패키지와 그 데이터, 자기 입력만 읽습니다. 홈 폴더 안팎의 다른 파일과 다른 임시 폴더는 읽지 못하고 자기 작업 폴더에만 씁니다. 다른 프로그램을 실행하거나 소켓을 열 수 없습니다. 시간은 CPU 60초·벽시계 120초, 메모리는 1.5GB로 제한합니다. Linux는 커널이 주소 공간을 제한합니다. macOS는 이 제한을 강제하지 않아서 부모 프로세스가 0.2초마다 작업의 상주 메모리를 읽고 넘으면 중단합니다. 따라서 macOS에서는 확인 간격 사이의 짧은 초과는 막지 못합니다. 격리를 쓸 수 없는 환경에서는 해당 작업을 보류합니다. 그러면 개선 제안이 생기지 않고 PDF 공유는 거절됩니다.

메일·일정 MCP는 이 컴퓨터의 루프백 서버만 씁니다. `LOUNGE_MCP_URL`을 정하고 `lounge mcp grant --account gmail:work`로 한 계정을 허락합니다. 그때 서버의 도구 목록을 고정하고, 이후에는 `read_mail`·`read_calendar`만 호출합니다. 다음 경우에는 읽지 않고 해당 사건을 보류합니다. 다른 계정의 사건, 도구 목록·주소 변경, 15초 무응답, 도구 오류, 텍스트가 아닌 반환, `lounge mcp revoke` 이후입니다. 목록이 바뀌면 다시 허락해야 합니다. 읽은 내용은 신뢰하지 않는 자료로만 다룹니다.

인사·감사·공유만 있는 메일은 모델을 부르지 않고 카드 없이 조용히 기록합니다. 같은 스레드의 기존 약속도 바꾸지 않습니다. 감사 뒤에 정정·요청·날짜가 있으면 평소처럼 판단합니다. 집중 중에도 본문에 남은 시간이 0초 초과 30분 이하인 마감·회의가 있으면 카드와 고양이 상태에 같은 키와 긴급 표시를 붙여 한 번 알립니다. 시각은 수신 시점과 원본 시간대로 계산합니다. 보낸 사람이 넣은 긴급 표시, 취소·부정·인용, 다른 날짜, 이미 새 판본이 온 내용은 긴급으로 보지 않습니다. `lounge urgent off`로 이 예외를 끌 수 있습니다.

Docker용 명령은 아래와 같습니다. 이미지 빌드와 컨테이너 결과는 [기록](EVIDENCE.md)을 확인하세요.

```sh
docker build -t lounge:issue32 .
mkdir -p "$work/container"
docker run --rm --user "$(id -u):$(id -g)" --network none -v "$work/container:/out" lounge:issue32 lounge run --replay --fixtures demo
python tests/check_export.py "$work/container/runs.jsonl"
```

## 서비스와 제어

`lounge run --replay`는 로컬 소켓과 127.0.0.1의 7788 포트를 엽니다. 다른 셸에서 같은 가상환경과 LOUNGE_HOME으로 `lounge canvas` 또는 `lounge watch`를 실행합니다. `--no-canvas`로 서버를 끌 수 있습니다. 녹화 키와 일치하지 않는 입력은 재생할 수 없습니다. `--fixtures demo`는 별도 일회성 실행입니다.

| 할 일 | 명령 |
| --- | --- |
| 이력 조회 및 내보내기 | `lounge trace --event EVENT_ID`, `lounge trace --export runs.jsonl` |
| 내용 수정 후 새 요청 검토 | `lounge approve REQUEST_ID --edit args.json` |
| 승인, 거절, 10초 이내 취소 | `lounge approve REQUEST_ID`, `lounge approve REQUEST_ID --reject "사유"`, `lounge cancel REQUEST_ID` |
| 선호 후보 확인 | `lounge correct VERDICT_ID silent --note "사유"`, `lounge prefs list`, `lounge prefs confirm PREF_ID` |
| 흐름 검사 및 변경 | `lounge graph show meeting`, `lounge graph edit meeting --version 1 --file flow.json`, `lounge graph history meeting` |
| 개선과 복원 | `lounge improve --now`, `lounge proposals list`, `lounge proposals approve PROPOSAL_ID`, `lounge graph rollback meeting --to 1` |
| 원장 삭제 | `lounge forget --event EVENT_ID`, `lounge forget --all` |

삭제는 해당 저장소의 이벤트와 연관 자료에 적용됩니다. 원본 입력 파일, 별도 내보내기, 외부 백업은 남습니다. 전체 삭제 후에도 기본 프로필과 흐름 버전은 유지합니다. Mac 앱을 연결할 때는 같은 기본 경로인 `~/Library/Application Support/Lounge`를 사용합니다. 위 격리 시험은 앱을 연결하지 않습니다. Mac 빌드 방법은 [기존 README](../README.md)를 따릅니다. 접근성 수집은 macOS 권한이 필요하고 iPhone 공유는 별도 선택입니다.

## 구현 노트

- 기존 MacLounge의 고양이, 시스템 상태, iPhone 거실과 통신·빌드를 재사용합니다. 이번에 Mac의 LoungeBridge, 접근성 표본 수집과 대기열, 카드, WKWebView 및 iPhone 응답을 추가했습니다.
- [흐름](flows)은 LangGraph로 컴파일합니다. [에이전트](python/lounge/agent.py)는 Deep Agents SDK의 `create_deep_agent`와 읽기 도구, 판정, 초안, `interrupt_on`을 사용합니다. 재생 모델 응답은 직접 작성한 합성 도구 호출입니다. 승인 내용과 근거의 해시가 맞아야 하며 편집하면 재승인합니다. 실행기는 승인된 영수증을 한 번만 가져갑니다.
- Rust와 Python 참조 구현이 SQLite WAL 원장을 사용합니다. 체크포인트, 복구, 신호, 버전과 제안 등 일부 로직은 공통 Python 계층에 있습니다. [개선](python/lounge/graph/improve.py)은 소규모 사내 회의에 한정됩니다. 격리된 재생에서 최근 14일과 해당 흐름의 개발 사례를 비교합니다. 정기 실행은 한국 시각 02시, 카드 전달은 08시입니다. 승인된 버전은 새 이벤트에만 적용됩니다.
- 실환경 검증은 남아 있습니다. 합성 재생에는 외부 모델 호출도 실제 메일·일정 접근도 없습니다. 서비스의 모델 경로는 설정된 외부 공급자에게 자료를 보낼 수 있습니다. 승인 후 로컬 파일 준비까지만 지원하며 실제 송신, 캘린더 변경과 Mac 명령은 실행하지 않습니다. 로컬 JSON 가져오기와 명시한 공개 피드를 지원합니다. 모델과 메일·일정 읽기는 로컬 모의 서버에서 확인했습니다. 실계정 연동, LangSmith 기록, 실기기와 신규 Mac 설치, 실제 4주 평가는 검증하지 않았습니다.
