# MacLounge

쓰던 iPhone을 책상 위 Mac 상태판과 조작기로 다시 씁니다. 처음 한 번 USB로 기기를 등록하고, 같은 Wi-Fi에서는 케이블 없이도 다시 연결하는 것이 목표입니다.

첫 화면은 CPU, 메모리, 저장공간을 보여줍니다. 고정된 픽셀 사과의 여섯 색은 위에서 아래로 전환되고, CPU 부하가 높으면 전환이 빨라집니다. 다운로드 폴더 열기, 모든 창 보기, 화면 캡처는 즐겨찾기에서 한 번 누릅니다. UI는 짧은 조작 동선과 그림 중심의 표시를 사용합니다.

## USB 상태판 실행

macOS 14 이상, iOS 17 이상과 Xcode, XcodeGen이 필요합니다. 저장소에서 프로젝트를 생성한 뒤 엽니다.

```sh
xcodegen generate
open MacLounge.xcodeproj
```

1. `MacLoungeMac` 스킴을 Mac에서 실행하고 앱 창을 열어 둡니다.
2. `MacLoungePhone` 타깃의 Signing & Capabilities에서 기기에 설치할 수 있는 개발 팀을 선택합니다. iPhone을 USB로 연결하고 Mac 신뢰와 Developer Mode 설정을 완료한 뒤, Xcode에서 iPhone을 선택하고 앱을 실행합니다.
3. iPhone에서 **등록 코드 표시**를 누른 뒤 Mac에서 해당 USB 기기와 6자리 코드를 입력합니다. Mac의 **iPhone에 디스크 여유 공간 표시**를 켜면 세 지표가 모두 표시됩니다.
4. iPhone의 즐겨찾기 또는 휠로 동작을 선택하고 가운데 버튼으로 실행합니다. **폴더 선택**은 Mac에서 변경합니다. 화면 캡처 결과는 Mac의 그림/MacLounge 폴더에 저장됩니다. 캡처가 거부되면 Mac에서 화면 기록 권한을 요청하고 시스템 설정에서 허용합니다.

연결이 끊기면 iPhone에 마지막 지표와 **갱신 중단**이 표시됩니다. Mac 앱 창을 열어 둔 상태로 케이블을 다시 연결하고 iPhone 앱을 앞에 두면 같은 등록으로 갱신이 재개됩니다. Mac을 바꾸려면 양쪽 앱에서 등록을 해제한 뒤 새 코드를 사용합니다.

`swift test`는 공용 메시지, 인증, 연결 상태를 검증합니다. Xcode에서 `MacLoungePhone` 스킴으로 iPhone 시뮬레이터 테스트를 실행하면 등록, 상태 갱신, 동작 응답, 오래된 지표 표시, 앱 복귀를 확인합니다.

제품 구현은 [로드맵](docs/ROADMAP.md#마일스톤)을 따릅니다.

- [개발 목표와 완료 기준](docs/GOAL.md)
- [GitHub 마일스톤](https://github.com/Two-Weeks-Team/maclounge/milestones)
- [MIT 라이선스](LICENSE)
