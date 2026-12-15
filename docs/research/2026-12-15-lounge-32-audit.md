# 라운지 #32 심사 근거 점검 기록

2026년 12월 15일 KST · [출품 계획](2026-12-15-lounge-32-plan.md) · [재현 코드](lounge32_probe.py) · [새 실험의 원시 결과](2026-12-15-lounge-32-probe.jsonl)

## 평가 대상을 구별하는 방법

- [#32](https://github.com/Two-Weeks-Team/maclounge/issues/32)의 본문과 댓글을 GitHub CLI로 확인했다. 본문 SHA-256은 `ce6447c555e16ae489e75819bd94aecdb490219053dd2a98066d115401cf2a49`다. §19.1의 100점은 설계 목표다. 대회 공고가 세부 요소별 부분 점수를 공개하지 않아 보고서에서는 점수 산식을 따로 표시했다.
- 현재 `moonfish`는 `2bc8cefa5bf0d1b457af264639312fe051417848`과 복사 당시 수정 20개·새 파일 88개다. 원본과 동일하다는 전제는 18시 58분 시점에만 유효하다. 당시 파일별 확인 기록은 `~/orca/worktree-transfer/maclounge-32-moonfish-92mtn6r6/source.json`이다.
- 심사 대상 후보인 옆 워크트리 `../lounge-submission-32`는 `94add9007bc3c0b3cc07eb0b17aa970388441544`이며 시작과 확인 종료 시 Git 변경이 없었다. 아래 경로는 별도 표시가 없으면 **이 원본 루트 기준**이다. 구현 `254692f4442ac845994dce450b1001cc9b9a5da5` 이후에는 문서와 대조 스크립트만 달라졌다. `git diff 254692f 94add90 --stat`으로 확인해 같은 구현의 기록을 재사용했다.
- 기존 검토 묶음 `.local32/output/lounge-32-review.zip`은 소스 `81b7628e5b622d3fac32ace8ab80efc4a3e02b32`를 담고 있다. PDF 1쪽에는 팀명 미확인, 9쪽에는 합성 평가, 10쪽에는 당시 Docker 미검증으로 적혀 있다. `pdfinfo` 10쪽, `ffprobe` 173초, `shasum -a 256 -c SHA256SUMS` 15개 일치. 기존 영상의 장면 구성은 `timeline.txt`와 제작 기록을 근거로 했다. 이번에 전 구간을 시청해 사용성을 평가하지 않았다.
- `lounge/EVIDENCE.md`, `lounge/REVIEW.md` 및 `.local32/next/python-final.log`에 Python 60건과 참조 경로 추가 9건 통과가 기록돼 있다. 기존 복구 시험과 앱 시험은 각각 해당 기록의 버전에만 적용한다. 격리 Linux ARM64에서의 Docker 재현은 `.local32/next/dbuild4.log`, `drun-final.log`, `dnet.log`에 있다. 호스트 Docker의 장애가 해결됐다는 뜻은 아니다. 이번 감사에서는 전체 빌드와 시험을 반복하지 않고 변경 판단이라는 빠진 조건을 새로 시험했다.

## 이번에 직접 실행한 비교

| 합성 입력 | 관찰 | 해석 |
|---|---|---|
| 똑같은 회의 재수신 | 첫 판정은 act, 두 번째는 silent. 원래 요청 유지 | 동일 재전송 억제는 맞다 |
| 전달 기한만 다음 주로 정정 | Duplicate. 원래 ‘내일 공유’ 초안을 승인하면 mock done | 기한 반영 누락 |
| 직접 회신했다는 새 원문 | Duplicate. 옛 요청 승인 후 mock done | 침묵만으로 이미 생긴 대기 작업을 정리하지 못한다 |
| 수신자 삭제와 참석 취소 | Duplicate. 옛 요청 승인 후 mock done | 기존 수신자에 대한 요청 무효화 누락 |
| 실제 calendar 변환 함수로 같은 제목·시작 시각에서 참석자만 교체 | New → Duplicate | 실제 변환을 거쳐도 같은 결과 |
| URL·제목이 같은 공고의 20일 마감을 17일로 변경 | New → Duplicate | 회의 이외에도 영향 |
| 프로필에 사내 회의 선호 한 줄 추가 | 기본 키 found, 변경 키 cassette miss | 고정 재생이 지원하는 입력 한계. 실모델의 성능은 판단할 수 없다 |

각 회의마다 새 임시 DB에서 시작했다. 기본 fixture로 Deep Agents SDK와 합성 모델을 거쳐 승인 요청까지 만든 뒤, 새 이벤트를 원장에 넣었다. `runner.py:101–103`에서 New에만 후속 판단이 일어난다. Duplicate일 때 기존 요청을 **명시적으로 승인**하고 시험 시계를 11초 전진시켜 파일 모의 실행기만 호출했다. 승인 우회나 실제 오발송을 관찰한 것은 아니다. 현재 사본의 Python 참조 구현과 최신 원본의 Python·Rust에서 같은 결과가 나왔다. 서로 연관된 합성 반례이므로 일반 실패율을 추정하지 않는다.

### 재현 명령

현재 moonfish 루트에서 실행한다. 원본이 보유한 Python 3.12 환경과 기존 네이티브 확장을 사용했다. 네이티브 확장 파일 `lounge/python/cottage/_core.abi3.so`의 SHA-256은 `1f19dbfd622988aff480aa06604f55be23ff0efd7c2907534513effcad715390`이다. 별도 재빌드 없이 같은 구현의 Rust 키 계산도 소스에서 대조했다. 환경 변수를 비우고 임시 HOME에 실행했다. 민감한 자료나 외부 모델·메신저·메일 서비스는 사용하지 않았다.

```sh
src="$PWD/../lounge-submission-32"
work="$(mktemp -d)"
env -i PATH="$PATH" HOME="$work" PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$src/lounge/python" \
  "$src/.venv/bin/python" docs/research/lounge32_probe.py \
  "$src/.local32/output/runs.jsonl" "$src/.local32/next/final254.jsonl" \
  "$src/.local32/next/isolated.jsonl" > "$work/latest.jsonl"
env -i PATH="$PATH" HOME="$work" PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$PWD/lounge/python" \
  "$src/.venv/bin/python" docs/research/lounge32_probe.py --ref-only > "$work/copy.jsonl"
cmp "$work/latest.jsonl" docs/research/2026-12-15-lounge-32-probe.jsonl
head -1 "$work/latest.jsonl" | cmp - "$work/copy.jsonl"
python3 "$src/lounge/tests/compare_export.py" "$src/.local32/output/runs.jsonl" \
  "$src/.local32/next/final254.jsonl" "$src/.local32/next/isolated.jsonl"
python3 "$src/lounge/tests/check_export.py" "$src/.local32/next/isolated.jsonl"
```

종료 코드 0은 관찰과 비교가 끝났다는 의미다. **변경 인식은 실패했다.** 코드 수정 뒤에는 이 파일과 같아야 한다는 조건을 없애고 계획서의 R01–R09 기대 결과로 교체한다.

## 왜 기존의 높은 지표로 발견되지 않았는가

1. `lounge/python/cottage/core.py:225–263`, `lounge/crates/cottage-core/src/ledger.rs:52–74`는 출처·종류·URL·제목을 비교한다. `lounge/python/lounge/connections.py:166–184`의 피드도 같은 판단을 먼저 한다. 원문 변경이 후속 판단에 도달하지 않는다. 현재 사본도 `lounge/python/cottage/core.py:219`의 키가 같다.
2. `lounge/python/lounge/agent.py:103–125`의 이전 상태 조회는 판정, 초안 종류, 영수증 상태를 최대 10건 읽는다. 최신순 정렬과 원문 판본 차이가 없다. 검토본과 격리 재현본 각각 25줄 중 18개가 이벤트다. 나머지는 그래프와 제안 관련 기록이다. **17개 prior 근거가 모두 빈 배열**이다. 7행과 8행의 회의 ID도 review와 review-0으로 다르다. 2행은 입력 자체에 ‘답장 완료’가 있다. 과거 답장을 실제로 찾아낸 사례와 구분한다.
3. `lounge/fixtures/build.py:13–41`에서 도구·판정·초안을 작성하고 `lounge/python/lounge/replay.py:14–33`가 입력과 프로필 해시로 조회한다. `agent.py:255–290`에서는 SDK가 실제 호출되지만 응답은 재생한다. `commands.py:132–151`에서 기본 eval은 합성 평가로 가며 --add가 별도 모델 경로다. 모델 키를 넣는 것만으로 기본 80건이 새 추론으로 바뀌지 않는다.
4. `quality.py:16–26,135–193`의 개인화는 역할과 목표를 함께 바꾸며, 정답은 사건 순번과 프로필 번호로 정한다. `.local32/output/metrics.json`의 시험 80건과 개인화 80건은 대본 일치 100%다. 개선 시험 12건은 양성 0개라 항상 보류해도 12/12다. 개발 기록의 9개 중 7개 메모 전환은 합성 비교다. 거절 20→0도 모든 사내 초안을 거절한 가정이다. 실제 사용자 효과, 독립 합의도, 모델 지연의 측정값은 없다.
5. `graph/improve.py:15–45,130–156`은 거절 3회 후 소규모 내부 회의를 메모로 돌리는 한정된 규칙이다. 중요한 외부 약속이 회의 내용에만 적혀 있을 때를 별도로 시험해야 한다. `agent.py:36–55,224–245`에서는 잘못된 근거의 호출이 도구 기록 전에 반환되고, 초안 없는 act가 같은 판정에서 hold로 바뀐다. 이 두 가지는 코드에서 확인한 추적 공백이며 별도 실행으로 검증하지 않았다.

`.local32/next/final254.jsonl` SHA-256은 `00ac172365ceb7210203964336ae0e3b8e2f4af92c7f48b1da691135a9192418`이다. 검토본과 두 최신 실행에서 `compare_export.py`가 각각 25줄의 선택된 필드를 같다고 판정했다. 원문 전체의 바이트 일치나 새로운 문제에서의 판단력까지 보장하지 않는다.
