# MacLounge 로드맵

Mac과 iPhone은 SwiftUI로 개발합니다. 공용 Swift 패키지는 상태·동작 메시지와 연결 상태를 정의합니다. Mac 앱이 지표를 수집하고 Mac 동작을 실행하며, iPhone 앱은 화면과 버튼을 담당합니다. 테스트 대상은 MacBook Pro 16″ M1 Max와 iPhone 13으로 시작합니다.

## 마일스톤

| 순서 | 사용자에게 제공하는 결과 | 수용 기준 |
| --- | --- | --- |
| [M1 USB 상태판](https://github.com/Two-Weeks-Team/maclounge/milestone/1) | 케이블로 Mac을 등록하고, 사과의 여섯 색과 CPU %, 메모리 사용/전체, 디스크 여유 공간을 본다. 즐겨찾기에서 다운로드 또는 고른 폴더, 모든 창 보기, Mac 화면 캡처를 실행한다. 휠과 버튼으로 탐색한다. | iPhone 13에서 유선 경로로 60분간 실제 지표를 표시한다. 물리적 케이블 분리·재연결, 앱 복귀, stale 표시, 폴더 변경, 세 동작과 화면 녹화 권한 거부, VoiceOver·동작 줄이기를 확인한다. |
| [M2 Wi-Fi 복귀](https://github.com/Two-Weeks-Team/maclounge/milestone/2) | USB로 한 번 등록한 다음 같은 Wi-Fi에서 자동으로 다시 연결한다. USB가 있으면 유선을 우선한다. | Mac·iPhone 앱을 다시 열어도 등록이 이어진다. 미등록·등록 해제된 기기는 거부된다. 로컬 네트워크 권한 거부 시 유선을 사용할 수 있다. 경로가 바뀌어도 동일 동작이 두 번 실행되지 않는다. |
| [M3 첫 오픈소스 공개](https://github.com/Two-Weeks-Team/maclounge/milestone/3) | MIT 소스와 설치 절차, 검증 가능한 Mac·iPhone 배포 후보를 제공한다. 공개 테마는 자체 제작 화면과 그래픽을 사용한다. | 새 환경 사용자가 문서만 보고 두 앱 설치 → USB 등록 → 케이블 제거 → Wi-Fi 복귀 → 다운로드 열기를 재현한다. Mac 서명·공증, iPhone TestFlight 후보와 관련 배포 조건을 확인한다. 재현 기록과 짧은 사용 영상을 제공한다. |
| [M4 Tailscale 원격 연결](https://github.com/Two-Weeks-Team/maclounge/milestone/4) | 사용자가 켰을 때 외부 네트워크에서도 Mac 상태를 보고 등록된 동작을 실행한다. 연결 우선순위는 USB → 같은 Wi-Fi → Tailscale이다. | iPhone 셀룰러 또는 다른 Wi-Fi에서 깨어 있는 Mac에 연결한다. 테일넷 정책과 MacLounge 기기 인증을 둘 다 확인한다. 중단·복귀에서 요청을 중복 실행하지 않는다. |
| [M5 지금 할 일 추천](https://github.com/Two-Weeks-Team/maclounge/milestone/5) | 사용자가 고른 Mac 미리 알림 목록을 바탕으로 iPhone에 필요한 할 일 한 건을 표시한다. 지금 하기·미루기·완료를 반영해 Mac에서 다음 우선순위를 계산한다. | 권한 거부·회수, 지정 목록 삭제, 미룬 항목 재등장, 완료 제거, 선택 이력에 따른 순위 변화를 검증한다. 추천을 꺼도 USB 상태판과 Mac 동작을 사용할 수 있다. |

## 검증 기록

2026-12-05 실기기에서 임시 iPhone 앱으로 USB 왕복 36회가 성공했다. 24회는 USB 전용 포트 중계를 사용했고 12회는 Mac의 USB 연결 서비스를 직접 호출한 테스트 클라이언트로 진행했다. 포트 중계를 종료하고 다시 시작한 뒤에도 왕복이 가능했다. 실제 지표와 동작, 물리적 분리 후 자동 복구는 M1 수용 시험에서 확인한다.
