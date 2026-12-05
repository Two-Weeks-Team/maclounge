# MacLounge 개발 목표

[로드맵](ROADMAP.md#마일스톤)의 **M1부터 M5까지** 순서대로 구현하고, 각 마일스톤의 PR·독립 검토·검증 결과를 남긴다. 마지막 마일스톤까지 수용 기준을 충족하고 GitHub에서 닫혔을 때만 Codex Goal을 완료한다.

## 역할

- **1번 탭 · 관리 Codex**는 초기 지시를 받아 마일스톤 순서, 검토 요청, 완료 판단을 맡는다. 작업자가 보내는 PR, 커밋 SHA, 체크 결과를 확인하고, 리뷰 가능한 상태에서 Claude에 독립 검토를 부탁한다.
- **2번 탭 · Claude**는 각 PR의 지정된 SHA를 읽기 전용으로 검토한다. 발견 사항에는 심각도, 근거 위치, 재현 또는 확인 방법을 적는다. 같은 Orca 프로젝트에서는 이 한 세션을 계속 쓴다.
- **3번 탭 · 실행 Codex**는 이 문서를 목표로 사용해 마일스톤별 작업을 진행한다. 구현·검증 후 새 PR 또는 수정한 PR의 현재 SHA와 증거를 관리자에게 전달한다. 다음 마일스톤으로 넘어가는 기준은 관리 Codex의 완료 확인이다.

## 진행과 검증

1. GitHub 마일스톤 [M1](https://github.com/Two-Weeks-Team/maclounge/milestone/1), [M2](https://github.com/Two-Weeks-Team/maclounge/milestone/2), [M3](https://github.com/Two-Weeks-Team/maclounge/milestone/3), [M4](https://github.com/Two-Weeks-Team/maclounge/milestone/4), [M5](https://github.com/Two-Weeks-Team/maclounge/milestone/5) 중 가장 먼저 열린 단계의 수용 기준을 읽는다. 마일스톤마다 변경을 하나의 PR로 묶는다.
2. 제품 코드는 MacLounge 저장소에서 작성하고 MIT 라이선스로 관리한다. Mac과 iPhone 앱에 필요한 기능부터 구현한다. 개발자 프로비저닝, 기기 인증, 개인 정보 권한을 유효한 경로로 처리한다. 개인 식별자, 서명 자료, 비밀 및 로컬 작업 경로는 공개 자료에서 제거한다.
3. 각 PR에 완료된 수용 기준, 실행한 명령, 테스트 결과, 실기기 결과, 남은 제약을 기록한다. GitHub PR의 현재 head와 체크는 `gh pr view`와 GitHub 체크에서 다시 확인한다. 연결 테스트는 전송 경로와 실제 수행한 재연결 조건을 구분해 기록한다.
4. Claude의 독립 검토를 받은 정확한 head에서 필수 체크와 해당 실기기 기준이 충족되면 관리 Codex가 마일스톤을 닫는다. 결함을 수정해 head가 바뀌면 관련 체크와 독립 검토를 다시 확인한다.
5. 서명·외부 계정·물리적 입력 등 실제로 필요한 조건에 막히면 같은 단계에서 독립적으로 가능한 검증을 끝낸다. 관리 Codex에게 완료된 항목, 실패 근거, 필요한 조치 하나를 보낸다. 미실행 확인은 미검증으로 남긴다.
