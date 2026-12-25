# 납기 정정과 인계 재현

[English](team-preview.en.md) · [첫 배정 연습](first-assignment.md) · [호환표](team-compatibility.md)

두 저장소의 합성 시험으로 일정 변경과 후임자의 검토 범위를 확인한다. 이 과정은 임시 원장을 사용한다. 개인용 앱 등록, 모델 키, 네트워크 권한이나 실사용 문서가 필요 없다.

## 두 소스 준비하기

macOS에서 Git, Xcode와 Swift, Python 3.12, Rust 1.95.0과 Cargo를 준비한다. [MacLounge](https://github.com/Two-Weeks-Team/maclounge)와 [AgentCottage](https://github.com/Two-Weeks-Team/agentcottage)를 나란히 받는다. 이 문서가 포함된 MacLounge 커밋을 체크아웃한다. 옆의 `agentcottage`에는 [AC05 병합 커밋](https://github.com/Two-Weeks-Team/agentcottage/commit/5e0bce12bda8ce00d8de520525cc527b5ad1f63d)이 있어야 한다. 얕은 복제라면 해당 커밋을 먼저 가져온다. 처음 빌드할 때 잠금 파일에 지정된 의존성을 내려받을 수 있다.

MacLounge 루트에서 다음 명령을 실행한다. MacLounge의 정확한 SHA는 실행 시 주입한다. 두 저장소 모두 커밋된 파일을 사용한다. 수정 중인 파일과 기존 빌드 결과는 포함하지 않는다.

```sh
ml=$(git rev-parse HEAD)
ac=5e0bce12bda8ce00d8de520525cc527b5ad1f63d
out=$(mktemp -d)
python3.12 -B Scripts/check_team_preview.py --maclounge-sha "$ml" \
  --agentcottage ../agentcottage --agentcottage-sha "$ac" --out "$out/run"
cat "$out/run/preview-manifest.json"
```

두 저장소의 통합 시험은 `MACLOUNGE_PREVIEW_AGENTCOTTAGE=../agentcottage python3.12 -B -m unittest discover -s Tests/Release -p test_team_preview.py -v`로 실행한다. 경로를 생략하면 방어 조건만 시험하고 실제 두 번의 재현은 건너뛴다. 각 회차의 Rust 산출물은 해당 임시 사본의 `target`에만 둔다. 전체 로컬 CI에서는 이 경로가 필수다. [로컬 CI 절차](local-ci.md)에 따라 같은 실행의 `preview/` 폴더와 로그 네 개를 병합 검증까지 보관한다.

## 결과 읽기

1. `deadline`에서 사례 `due-01`의 1판 2026-12-22와 2판 2026-12-27을 확인한다. Swift의 `testRevisionDisplay`는 뒤늦은 1판을 무시하고 열람 권한 철회 뒤 본문을 지운다. 납기 자료 자체의 상태는 승인 대기이고 효과는 0건이다.
2. 별도 문서 시험의 `readback`에서 `start.execution_id`와 `effect.execution_id`가 `team:op-1`로 일치하고 관찰자가 `audit`인지 확인한다. `rust-1.log`의 `verified false before`와 `verified true before`를 비교한다. 실행 ID가 있어도 판독 전에는 `unknown`이다. 인계 수락 뒤에도 기존 영수증을 유지한다.
3. 같은 로그의 `packet`에서 인계 제안 시점의 `open_items`를 살펴본다. 독립 판독과 비용 정산은 동시에 남을 수 있다. 현재 값은 원장의 `execution_status`로 다시 읽는다. `swift-1.log`의 `testHandoffPreview`는 제안이 바뀌면 이전 화면의 수락을 거부한다. 수락은 새 실행이나 승인 승계를 허용하지 않는다.
4. 두 사본에서 각각 `FirstAssignment.swift`의 점검표 문구와 순서를 AC05의 `skill-checklist-v1.json`과 정적으로 대조한다. `runs`가 2인지 확인한다. 두 번째 임시 사본에서 같은 결과가 나와야 명세가 생성된다. 재검증할 때는 새 출력 폴더를 쓴다. 실패하면 로그를 보존하고 SHA, 계약 해시, 실제로 선택된 시험과 판독 기록부터 확인한다.

이 검사는 Swift 화면 모델과 Rust 원장 시험을 분리해 실행한다. 실제 앱의 첫 배정은 [연습용 방](first-assignment.md)에서 확인할 수 있다. 로컬 인계 미리보기의 거절은 이 화면에서 요청을 중단한다. 실제 수락은 인증된 후임자의 AC05 로컬 API 호출로만 확정된다. 원격 인계, 공동 실행 기본 활성화, 공개 배포는 이 절차에 포함되지 않는다. 되돌릴 때는 이 명령이 만든 출력만 제거한다. 기존 미확인 실행은 원장에서 다시 판독한다.
