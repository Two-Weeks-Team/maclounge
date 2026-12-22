# MacLounge 공동 개발 목표

Mac과 iPhone에서 질문, 작업 요청, 승인을 구분하고 사용자가 검토한 변경만 Mac에서 실행하도록 한다. 결과와 인계 내역을 두 기기에서 확인할 수 있어야 한다.

[공동 비전](../AGENTS.md) · [이 저장소의 단계별 수용 기준](superpowers/plans/2026-12-22-maclounge-team-release.md) · [AgentCottage 연계 계획](https://github.com/Two-Weeks-Team/agentcottage/blob/main/docs/superpowers/plans/2026-12-22-agentcottage-team-release.md)

## 진행 순서

ML01–ML07은 기본 개발 단계다. ML08과 ML09는 각각 선행 조건과 실제 시험 환경을 확인해 진행하는 선택 실험이다. 기존 M1–M5 목표와 배포 기록은 구분해서 보존한다.

| 마일스톤 | 선행 병합 | 태스크 순서 |
| --- | --- | --- |
| [ML01 · Mac과 iPhone 개발 환경 재현](https://github.com/Two-Weeks-Team/maclounge/milestone/6) | AC01 | [#42](https://github.com/Two-Weeks-Team/maclounge/issues/42) · [#43](https://github.com/Two-Weeks-Team/maclounge/issues/43) · [#44](https://github.com/Two-Weeks-Team/maclounge/issues/44) |
| [ML02 · 질문·지시·승인 의도 구분](https://github.com/Two-Weeks-Team/maclounge/milestone/7) | ML01, AC02 | [#45](https://github.com/Two-Weeks-Team/maclounge/issues/45) · [#46](https://github.com/Two-Weeks-Team/maclounge/issues/46) · [#47](https://github.com/Two-Weeks-Team/maclounge/issues/47) |
| [ML03 · 팀 대화에서 근거와 정정 확인](https://github.com/Two-Weeks-Team/maclounge/milestone/8) | AC03, ML02 | [#48](https://github.com/Two-Weeks-Team/maclounge/issues/48) · [#49](https://github.com/Two-Weeks-Team/maclounge/issues/49) · [#50](https://github.com/Two-Weeks-Team/maclounge/issues/50) |
| [ML04 · iPhone 승인과 Mac 실행 연결](https://github.com/Two-Weeks-Team/maclounge/milestone/9) | AC04, ML03 | [#51](https://github.com/Two-Weeks-Team/maclounge/issues/51) · [#52](https://github.com/Two-Weeks-Team/maclounge/issues/52) · [#53](https://github.com/Two-Weeks-Team/maclounge/issues/53) |
| [ML05 · 팀 인계 화면과 소스 프리뷰](https://github.com/Two-Weeks-Team/maclounge/milestone/10) | AC05, ML04 | [#54](https://github.com/Two-Weeks-Team/maclounge/issues/54) · [#55](https://github.com/Two-Weeks-Team/maclounge/issues/55) · [#56](https://github.com/Two-Weeks-Team/maclounge/issues/56) |
| [ML06 · 선제 제안과 내부 베타 평가](https://github.com/Two-Weeks-Team/maclounge/milestone/11) | AC06, ML05 | [#57](https://github.com/Two-Weeks-Team/maclounge/issues/57) · [#58](https://github.com/Two-Weeks-Team/maclounge/issues/58) · [#59](https://github.com/Two-Weeks-Team/maclounge/issues/59) |
| [ML07 · Mac 앱과 iPhone 시험 배포](https://github.com/Two-Weeks-Team/maclounge/milestone/12) | AC07, ML06 | [#60](https://github.com/Two-Weeks-Team/maclounge/issues/60) · [#61](https://github.com/Two-Weeks-Team/maclounge/issues/61) · [#62](https://github.com/Two-Weeks-Team/maclounge/issues/62) |
| [ML08 · 한글 입력과 저장을 관찰할 시험 앱](https://github.com/Two-Weeks-Team/maclounge/milestone/13) | ML04 | [#63](https://github.com/Two-Weeks-Team/maclounge/issues/63) · [#64](https://github.com/Two-Weeks-Team/maclounge/issues/64) · [#65](https://github.com/Two-Weeks-Team/maclounge/issues/65) |
| [ML09 · MLX 기반 한국어 요약과 선제 제안](https://github.com/Two-Weeks-Team/maclounge/milestone/14) | ML06 | [#66](https://github.com/Two-Weeks-Team/maclounge/issues/66) · [#67](https://github.com/Two-Weeks-Team/maclounge/issues/67) · [#68](https://github.com/Two-Weeks-Team/maclounge/issues/68) |

두 프로젝트는 공동 계획의 **전체 순서**와 각 단계의 **선행**을 함께 따른다. 기본 단계는 같은 번호의 AgentCottage PR이 먼저다. 후속 A는 ML08 → AC08, 후속 B는 AC09 → ML09 순서다. 선행 단계가 진행 중일 때는 환경 확인, 기존 시험 재현과 독립 준비를 진행한다. 선행 병합을 확인한 뒤 호환되는 버전에서 연동을 검증한다.

## 구현과 검증

1. 최신 `main`에서 첫 미완료 단계를 선택한다. 계획서의 단계별 완료 조건과 세 이슈의 예상 결과, 검증 명령을 기준으로 삼는다. 자동 시험과 실기기·사람 검증을 구분하고 필요한 환경과 실패·복구 판정을 실행 전에 기록한다.
2. 마일스톤당 PR 하나를 만든다. 이슈 하나당 시험과 구현을 포함한 커밋 하나를 순서대로 쌓는다. 검토 중 수정은 해당 커밋에 반영한다. 각 시험은 재시도를 포함해 두 시간 이내에 끝내고 실제 관찰 시간을 기록한다.
3. 실행 담당자는 두 저장소의 기준 SHA, PR의 head SHA, 환경, 명령, 종료 코드, 시험 수와 결과, 정제한 근거를 남긴다. 각 결과를 통과·실패·차단·미실행으로 구분한다. 모의 결과로 실기기나 사람의 검증을 대체하지 않는다.
4. 관리 담당자는 해당 head에 대해 Claude의 독립 검토와 필수 검사를 확인한다. 중요 지적을 해결하고 변경된 head를 다시 검토한다. 검사 시작이 막히면 깨끗한 사본에서 같은 필수 절차를 모두 통과하고 Claude의 명시적 GO를 기록한다. 실제 실패는 수정 후 다시 검증한다.
5. 수용 기준이 충족되면 관리 담당자가 검토한 head를 지정해 merge commit으로 병합한다. 원격 `main`의 내용과 적용되는 검사를 확인하고 PR과 근거를 연결한 다음 세 이슈와 마일스톤을 닫는다. 상대 프로젝트에 확정된 버전과 변경점을 전달하고 다음 단계를 진행한다.

## 종료 조건

기본 단계의 구현·검증·병합을 확인하고 선택 실험의 수행 여부와 근거를 별도로 기록한다. 시작한 실험은 해당 수용 기준을 적용한다. 전제 조건이 빠진 실험은 열린 상태로 남긴다. 필요한 증거가 없으면 해당 작업을 완료 처리하지 않는다. 막힌 이유와 재개 조건을 남기고 독립적으로 가능한 작업을 계속한다.

기존 기기 등록과 데이터를 보존한다. 실제 참여자, 배포용 서명, 공증, TestFlight 업로드에는 각각 필요한 권한과 증거가 있어야 한다. 비용 발생, 외부 프로젝트 제출, 실사용 데이터 전송, 공개 배포는 개발 완료와 별개로 다룬다.
