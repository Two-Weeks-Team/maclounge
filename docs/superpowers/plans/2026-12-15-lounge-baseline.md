# 0단계 · 개발 기준을 맞추고 첫 실패를 확인하는 방법

> 2026-12-16 개발 착수 이후 #32의 알림 세부 기준은 [알림 판단 구현·수용 기준](2026-12-16-lounge-notifications.md)에서 관리한다. 아래 평가와 승인 상태는 작성 시점의 이력이다. 기술 범위와 작업 순서는 [해커톤 요건과 기술별 인수표](2026-12-16-lounge-hackathon.md)의 H0~H5와 T01~T10을 따른다.

[구현 계획](2026-12-15-lounge.md) · [원장·통신 계약](2026-12-15-lounge-contracts.md) · [단계별 인수](2026-12-15-lounge-delivery.md)

**첫 개발 단위**는 동일한 회의에서 기한만 변경했을 때 이전 요청을 닫고 18일 초안을 준비하는 것이다. 단톡방·외부 모델·실기기 없이 검증한다. 이 문서의 준비 절차는 제품 구현이나 실제 계정 접속을 시작하지 않는다.

## 0A. 기준과 사본을 분리한다

- [x] 2026년 12월 15일 KST. moonfish의 HEAD는 `2bc8cefa5bf0d1b457af264639312fe051417848`. 복사 시점의 372개 파일 내용이 모두 일치했다. 별도 추가분은 계획·조사 자료다.
- [x] 원본 `94add9007bc3c0b3cc07eb0b17aa970388441544`의 396개 파일을 `git archive`로 풀고 원본과 대조했다. 복사본과 같은 파일 317개, 달라진 파일 55개, 추가 파일 24개, 사본에만 있는 기존 파일 0개다. §1의 `ledger.rs`, §7의 `connections.py`, 제출 검증 도구와 CI는 이 원본을 사용한다.
- [ ] 구현을 시작할 때는 기준 SHA와 두 워크트리의 상태를 다시 확인한다. 검증한 SHA에서 독립 개발 브랜치를 시작하고 현재 계획·시험 자료를 같은 상대 경로로 포함한다. 기존 사본과 원본은 보존한다. 이미 누군가 작업한 브랜치면 해당 커밋과 변경 파일을 먼저 대조한다. 아래 임시 사본은 시험용이다.
- [ ] 기존 사본에서 복사 이후 편집이 발견되면 파일별로 복사 당시 내용·현재 편집본·최신 기준을 비교한다. 당시 내용이 없고 해시만 남았다면 일치하는 원본을 찾기 전 자동 덮어쓰기를 금한다. 앱 리소스·생성물은 한쪽을 임의로 선택하지 않는다. 고유 변경을 옮긴 뒤 변경 내역과 테스트를 남긴다. 기준 SHA가 바뀌면 영향을 받는 시험을 다시 실행한다.

### 비파괴 점검 명령

moonfish 루트에서 Bash로 실행한다. 매니페스트는 이 호스트의 복사 기록이다. 다른 호스트에는 원본 SHA와 검증된 별도 변경 목록을 전달한다.

```bash
set -euo pipefail
MOON="$PWD"
BASE=94add9007bc3c0b3cc07eb0b17aa970388441544
export MOON BASE
git status --short --branch
git -C ../lounge-submission-32 status --short --branch
git merge-base --is-ancestor HEAD "$BASE"
test "$(git -C ../lounge-submission-32 rev-parse HEAD)" = "$BASE"
WORK="$(mktemp -d /tmp/ml32.XXXXXX)"
export WORK
git archive "$BASE" | tar -xf - -C "$WORK"
python3.12 - <<'PY'
import hashlib, json, os, pathlib, stat, subprocess
P = pathlib.Path
m = json.loads((P.home()/'orca/worktree-transfer/maclounge-32-moonfish-92mtn6r6/source.json').read_text())
def read(f):
    return [stat.S_IMODE(f.stat().st_mode), hashlib.sha256(f.read_bytes()).hexdigest()]
def paths(*cmd):
    return set(subprocess.check_output(cmd).decode().rstrip(chr(0)).split(chr(0)))
base = paths('git','ls-tree','-rz','--name-only',os.environ['BASE'])
copy = set(m['files'])
assert subprocess.check_output(['git','rev-parse','HEAD'],text=True).strip()==m['head']
assert all(read(P(k)) == v for k,v in m['files'].items())
assert copy <= base and len(base)==396 and len(copy)==372
assert all(read(P(os.environ['WORK'])/k)[1]==read(P('../lounge-submission-32')/k)[1] for k in base)
assert sum(read(P(os.environ['WORK'])/k)[1]!=m['files'][k][1] for k in copy)==55
extras = paths('git','ls-files','-co','-z','--exclude-standard')-copy
print('추가 파일을 대조할 것', sorted(extras))
assert not (extras & base)
PY
```

해시·파일 모드·기준이 다르면 비교 명령이 종료된다. 출력된 추가 파일 중 계획 자료 외 항목은 별도 인계 대상으로 기록한다. 사본의 전체 변경을 `94add90` 위에 다시 적용하면 이미 수정된 구현이 이전 상태로 돌아갈 수 있다.

## 0B. 깨끗한 환경에서 앱과 원장을 따로 확인한다

다음 명령은 위 셸에서 이어 실행한다. 일반 설치에는 네트워크가 필요하다. 설치 중 사용하는 패키지 저장소와 제품의 모델 계정은 분리한다. 새 가상환경에서 의존성 버전을 기록한다. 이 기준의 Node는 22.12 이상이며 CI와 맞출 때는 22 계열을 사용한다.

```bash
cd "$WORK"
xcodegen generate
swift test
for scheme in MacLoungeMac MacLoungePhone; do
  dest='platform=macOS'
  if [ "$scheme" = MacLoungePhone ]; then dest='generic/platform=iOS Simulator'; fi
  xcodebuild -project MacLounge.xcodeproj -scheme "$scheme" -destination "$dest" \
    -derivedDataPath "$WORK/dd" CODE_SIGNING_ALLOWED=NO build
done
python3.12 -m venv .venv
unset CONDA_PREFIX LOUNGE_REF LOUNGE_MODEL LOUNGE_FEEDS
source .venv/bin/activate
export LANGSMITH_TRACING=false LANGCHAIN_TRACING_V2=false LOUNGE_HOME="$WORK/home"
cd lounge
python -m pip install 'maturin>=1.8,<2' pytest
(cd canvas && npm ci && npm run build)
cargo test --workspace --locked
cargo build --locked -p cottaged
maturin develop --locked
export PATH="$PWD/target/debug:$PATH" PYTHONPATH="$PWD/python"
python -m pip list --format=freeze > "$WORK/packages.txt"
python -c 'from cottage.core import BACKEND; assert BACKEND=="rust"'
LOUNGE_KILLS=100 python -m pytest -qs
LOUNGE_REF=1 python -m pytest -q tests/test_expression.py
python tests/swift_socket.py
lounge run --replay --fixtures demo --out "$WORK/demo"
python tests/check_export.py "$WORK/demo/runs.jsonl"
python "$MOON/docs/research/lounge32_probe.py" > "$WORK/observations.jsonl"
head -2 "$MOON/docs/research/2026-12-15-lounge-32-probe.jsonl" | cmp - "$WORK/observations.jsonl"
```

마지막 `cmp`는 **수정 전 전용**이다. 동일 결과가 나와야 알려진 실패를 재현한 것이다. 수정 후에는 기존 관찰 파일을 바꾸지 않고 다음 절의 새 시험을 실행한다. 기존 프로브는 중복 분기에서만 승인하기 때문에 정정 후 실행 차단의 단독 증거로 쓰지 않는다.

## 0C. 성공한 빌드에서 실패하는 행동을 먼저 고정한다

- [ ] `lounge/tests/test_revisions.py`에 다음 시험을 추가한다. 최신 원본의 `meeting.json`은 판본과 발생 회차가 없으므로 아래와 같이 명시한다. 최초 재생 키가 달라지는 문제를 피하려고 원장을 직접 준비한다. `test_recovery.py`와 같은 준비 경로다.
- [ ] 구 구현에서는 날짜가 바뀌어도 같은 사건으로 합쳐져 실패해야 한다. 새 구현에서는 `New`와 새 ID, 과거 승인 차단, 파일 0개가 모두 필요하다. 이러한 시험 전용 입력에서 원문 조회는 고정된 테스트 원본으로 대체한다.

```python
import json
import pytest
from cottage.core import Core, stamp
from lounge.paths import ROOT
from lounge.executor import tick

@pytest.mark.parametrize("backend", ["ref", "rust"])
def test_revision_replaces_pending(tmp_path, backend):
    c = Core(tmp_path / "case.db", backend=backend)
    def receive(version, day):
        event = json.loads((ROOT / "fixtures/meeting.json").read_text())
        event["payload"].update(source_account="demo", occurrence="slot1",
                                source_version=version, read_mail=f"12월 {day}일 전달")
        return c.ingest(event)
    _, e = receive(1, 17)
    ev = c.add_evidence(dict(event_id=e["id"], source_ref="mail", excerpt="12월 17일 전달"))
    v = c.record_verdict(dict(event_id=e["id"], decision="act", evidence_ids=[ev["id"]]))
    req = c.request_approval(dict(verdict_id=v["id"], tool="send_email",
          args=dict(to="min@example.invalid", subject="시안", body="12월 17일 전달"),
          evidence_ids=v["evidence_ids"]))
    kind, newer = receive(2, 18)
    assert kind == "New" and newer["id"] != e["id"]
    with pytest.raises(ValueError, match="stale_revision"):
        c.decide(dict(request_id=req["id"], type="approve", device="cli", digest=req["digest"]))
    assert tick(c, stamp(seconds=11)) == []
    assert not list(tmp_path.glob("mock/*.json"))
```

명령은 `python -m pytest -q tests/test_revisions.py::test_revision_replaces_pending`이다. 참조와 Rust가 똑같이 실패한 지점부터 1단계에 착수한다. **두 구현을 한 번에 바꾸기 전에** 참조 구현만 고쳐 해당 사례의 참조 경로를 통과시키고 그 입출력을 Rust와 대조한다. 연속된 변경과 복구, 실제 초안 근거는 각각 2·3단계에서 검사한다.

## 0D. 이번 점검 결과

2026년 12월 15일 KST. **임시 사본에서만** 수행했다. 실제 개발 브랜치 통합과 기능 수정은 미실시다. 원본 로그 위치는 `~/orca/worktree-transfer/ml32-method-yR46WM/`이다. 세부 도구 버전은 Python 3.12.4, Xcode 27.2, XcodeGen 2.44.1, Swift 6.4.2, Cargo 1.95.0, Node 25.9.0이다. Node 22 CI의 동일 결과는 별도로 확인해야 한다.

| 검사 | 종료 코드와 관찰 | 원본 |
|---|---|---|
| 0A와 원본 비교 | 0 · 기존 372개 일치, 기준 396개 일치 | `compare.log, snapshot-check.log` |
| Swift 패키지 | 0 · XCTest 226+85+24 = 335건 통과 | `swift.log` |
| 서명 없는 빌드 | 0 · Mac과 iOS Simulator 빌드 성공. 설치와 기기 UI 시험 미실시 | `generate.log, mac.log, phone.log` |
| 캔버스·Rust | 0 · npm 빌드, Rust 2건 통과, cottaged와 확장 빌드 성공 | `canvas.log, rust.log, rust-build.log, mat.log, install.log` |
| 기존 Python 시험 | 0 · 60건 통과, 두 백엔드 각각 모의 전달 후 강제 종료 100회에서 중복 0 | `tests.log` |
| 참조 조건식과 소켓 | 0 · 200조건의 시험 1건, 양쪽 각각 ACK 51건·중복 0 | `ref.log, socket.log` |
| 고정 재생·알려진 결함 | 0 · 25행, 사건 18건, 모의 영수증 2개. 양쪽 프로브가 이전 관찰과 일치 | `demo.log, demo/runs.jsonl, probe.jsonl` |
| 새 0C 시험 | **1 · 참조와 Rust 모두 2건 실패**. 18일 정정이 `New` 대신 `Duplicate`였다. 이후 승인 단언까지 진행되지는 않았다 | `red.log, test_revisions.py` |

0B는 신규 환경용 절차다. 이번에는 독립 가상환경에 원본 설치본의 패키지 이름과 버전만 추출한 `deps.txt`를 사용했다. `uv pip install --offline -r "$LOG/deps.txt"`, `npm ci --prefer-offline --no-fund --no-audit`, `maturin develop --locked --skip-install` 후 `maturin develop --locked --uv --offline`을 실행했다. `LOG`는 위 원본 로그 폴더다. 가상환경과 빌드 산출물을 원본과 공유하지 않았다. 기본 패키지 설치 절차·기기 설치·실제 모델·계정 통합·전체 CI를 통과했다는 의미로 확대하지 않는다.
