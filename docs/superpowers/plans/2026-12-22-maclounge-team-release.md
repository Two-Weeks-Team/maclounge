# MacLounge 공동 개발과 공개 준비 계획

> MacLounge와 AgentCottage의 공동 계획이다. MacLounge의 기본 단계는 ML01~ML07이며 ML08과 ML09는 선택 실험이다. 각 단계의 링크에서 진행 상황을 확인할 수 있다.

**목표** Mac과 iPhone에서 사용자의 의도를 이해하고, 바뀐 근거와 실행 결과를 직접 확인할 수 있게 한다.

**구조** SwiftUI 화면과 기존 iPhone 세션을 사용한다. 공동 업무는 Mac의 전용 연결로만 전달하고 기존 Python과 Rust 원장은 단독 사용 경로에서 유지한다.

**기술 구성** SwiftUI, Swift 도구 5.10, macOS 14.0+, iOS 17.0+, Python 3.12 재현 환경(패키지 최소 3.11), Rust, Deep Agents 0.7.53, LangGraph 1.3.3, LangChain 1.7.0.

**기준** 이 파일의 공동 제품 규격과 루트 AGENTS.md를 함께 적용한다. 2026-12-22 기획안 · 기준 커밋 `47fb240d7e96804663b35ad69f519fe4d7b82dc1`. 모든 체크박스는 미실행 상태다.

## 공통 원칙

공동 비전을 따른다. 역할과 책임 → 기억과 출처 → 실행과 검증 순서로 쌓는다. 음성은 마지막 단계다. 실험·릴리스·외부 게시에 필요한 실제 환경과 권한은 기획만으로 부여되지 않는다.

이 문서에서 제시한 필드, 명령, 시험명, 새 파일, 버전 조합은 구현 목표다. 이미 지원하는 기능은 유지하고 변경된 동작을 검증한다.

## 검토할 위험과 회귀 시험

- 인용된 “좋아”가 승인으로 오인됨 → ML02.2에서 회귀 시험
- 연결 복구 직후 철회된 원문이 보임 → ML03.2에서 회귀 시험
- 두 경로가 같은 문서를 갱신함 → ML04.1에서 회귀 시험
- 사용자가 누른 직후 판본이 바뀜 → ML04.2에서 회귀 시험
- 미확인 작업이 완료처럼 보임 → ML04.3에서 회귀 시험

## 전체 순서

| 주차 | 목표 | 먼저 병합(후속 B는 순서 무관) | 다음 병합(후속 B는 순서 무관) | 공개·판정 기준 |
|---|---|---|---|---|
| 1–2주 | 처음 온 기여자가 직접 실행한다 | AC01 공개 기여 절차와 Rust 재현 시험 | ML01 Mac과 iPhone 개발 환경 재현 | 기여 안내와 이슈 양식, 오프라인 실행 기록을 공개할 준비를 한다. |
| 3–4주 | 누가 무엇을 맡는지 정한다 | AC02 역할과 권한의 경계 | ML02 질문·지시·승인 의도 구분 | 한국어 의도 시험과 역할 제약을 첫 외부 기여 후보로 정리한다. |
| 5–6주 | 왜 날짜가 바뀌었는지 설명한다 | AC03 프로젝트 기억과 변경 이력 | ML03 팀 대화에서 근거와 정정 확인 | 개인 기록 없이 다른 개발자도 재현할 수 있는 정정·철회 사례를 준비한다. |
| 7–9주 | iPhone에서 결정하고 Mac에서 확인한다 | AC04 시험 문서 실행과 독립 검증 | ML04 iPhone 승인과 Mac 실행 연결 | 첫 내부 종단 시연을 녹화한다. 외부 공유 전 합성 데이터와 계정 가림을 확인한다. |
| 10–12주 | 다른 담당자가 이어받는다 | AC05 담당자 교체와 명시적 인계 | ML05 팀 인계 화면과 소스 프리뷰 | 소스 프리뷰 후보를 묶는다. 두 저장소의 SHA와 호환되는 작업 규격을 함께 고정한다. |
| 13–16주 | 실제 에이전트 두 개로 가치를 검증한다 | AC06 실제 에이전트 연결과 취소 | ML06 선제 제안과 내부 베타 평가 | 안전성·사용성·품질 기준을 통과한 범위만 내부 베타 후보로 표시한다. |
| 17–20주 | 설치하고 되돌릴 수 있게 만든다 | AC07 CLI 배포와 데이터 복구 | ML07 Mac 앱과 iPhone 시험 배포 | 배포 조건을 충족한 산출물만 공개 후보로 올린다. 서명·TestFlight·업로드는 별도 실행 단계다. |
| 후속 A | 시험 앱에서 한글 저장을 검증한다 | ML08 한글 입력과 저장을 관찰할 시험 앱 | AC08 DeskDive로 제한된 앱 저장 검증 | 독립 검증을 통과한 앱과 버전만 실험 지원 목록에 표시한다. |
| 후속 B | 두 번째 Mac과 로컬 AI를 따로 평가한다 | AC09 두 Mac 사이의 안전한 인계 | ML09 MLX 기반 한국어 요약과 선제 제안 | 기본 기능을 유지하고, 검증을 마친 확장만 명시적으로 켤 수 있게 한다. |

같은 행의 두 항목은 각각 독립된 PR이다. 후속 A와 B는 기본 배포의 선행 조건이 아니다. 후속 B의 두 PR은 앞뒤 의존성이 없다.

## 공동 제품 규격

**첫 사용 장면**　Mac에서 “납기가 언제야?”라고 물으면 출처와 날짜만 답한다. “일정 초안을 고쳐 줘”는 제안을 만든다. 조사자와 검수자가 22일에서 27일로 바뀐 근거를 정리한다. “좋아”만으로는 문서를 바꾸지 않는다. iPhone에서 대상과 변경 내용을 확인한 사람이 최신안을 직접 승인하면 Mac이 격리된 시험용 schedule.md 한 개를 갱신한다. 결과를 따로 읽어 확인한 뒤 후임자가 남은 일을 인수한다. 고객에게 메일을 보내거나 앱을 배포하지 않는다.

**의도와 권한**　현재 대화방·발화자·바로 앞 질문·진행 중인 업무·승인 요청 번호를 대조한다. “이거 왜 이렇게 했어?”는 설명, “이렇게 하면 어때?”는 탐색, “수정해”는 작업 요청, “그대로 진행해”는 해당 안 검토, “좋네”는 평가, “나중에”는 보류, “취소해”는 해당 요청 취소, “알아서 해”는 기존 허용 범위 내 위임이다. 한 대상이면 맥락을 유지하고 둘 이상이면 차이 한 가지만 질문한다. 모델이 제시한 의도는 실행권을 만들지 않는다.

**업무 경계**　공동 업무의 역할·근거 버전·시작·점유·비용·인계·완료는 AgentCottage의 Rust 원장 한 곳에서 확정한다. MacLounge는 기존 페어링과 동의, 철회, 알림, 방별 표시를 맡는다. 두 저장소의 SQLite 파일을 공유하지 않는다. MacLounge 단독 모드는 그대로 유지한다. 공동 모드는 기본 비활성이며, 두 버전이 맞지 않거나 연결이 끊기면 공동 쓰기를 보류한다. 단독 실행기로 전환하지 않는다.

**규격 v1 제안**　AC03.3에서 계약 파일을 만들고 ML03.1에서 같은 시험 자료의 SHA를 고정한다. Mac에서 확인한 CLI를 자식 프로세스로 시작해 전용 표준 입출력으로 한 줄에 JSON 객체 하나를 주고받는다. 다른 기기에는 기존 등록과 인증을 거친 Mac 앱만 연결한다. 프로토타입은 하나의 등록된 절차와 합성 자료만 다룬다.

| 항목 | v1에서 고정할 값 |
|---|---|
| 식별 | schema = team.v1, project_id, room_id, case_id, request_id, operation_id는 문자열이다. revision과 assignment_epoch는 양의 정수다. |
| 동작 | action은 inspect, prepare, decide, status, cancel로 제한한다. AC05가 추가하는 handoff_offer, handoff_accept, import_skill은 두 쪽이 해당 능력을 확인했을 때만 사용한다. |
| 범위 | actor_id, device_id, role_id, target_id, source_digest, target_digest, draft_digest, expires_at을 검증한다. 해시는 소문자 SHA-256, 시각은 UTC로 표기한다. 실제 신원은 연결에서 확인한다. |
| 동의 | decision은 approve, reject, revoke 중 하나로 decide에만 보낸다. 만료와 권한 재검사를 통과한 명시적 동의만 사용한다. 승인 후 10초 동안 철회가 없으면 iPhone은 동일 세션에서 5초 안에 자동 확인한다. 미확인·철회는 시작 불가다. |
| 효과 | operation_id는 업무 한 번의 논리적 효과를 식별한다. 재전송과 인계에도 이 ID를 유지한다. prepare 이후 decide, status, cancel은 같은 operation_id로 원래 효과를 참조하며 각 요청에 별도 request_id를 쓴다. 같은 요청의 재전송은 request_id를 유지하고, 이때만 원래 요청과 본문 전체를 대조해 불일치하면 거부한다. 새 request_id로도 기존 효과의 대상이나 변경 내용을 바꿀 수 없다. 실행 중인 대상의 새 ID 우회도 막는다. 승인 후 근거·담당·기기·대상이 바뀌면 새 검토가 필요하다. |
| 결과 | prepared → awaiting_decision → pending_undo → ready → started → verifying → verified. 동의와 철회 창은 MacLounge에서 관리하고 실제 시작은 AgentCottage가 단독으로 확정한다. 거부 denied, 사전 보류 held, 이미 시작했으나 불명확한 unknown을 분리한다. |
| 복구 | status로만 조회하고 이전과 같은 영수증을 반환한다. unknown은 독립 판독 전까지 같은 대상의 실행을 계속 잠근다. 취소가 이미 완료된 변경을 되돌렸다고 표시하지 않는다. |

### 검증 묶음과 중단 조건

1. **문서 12건**　정상, 같은 ID 재전송, 저장 뒤 응답 유실 후 판독 성공은 각 효과 1회다. 거절·철회·구버전·권한 만료·대상 변조·다른 기기·권한 회수는 각 0회다. 출처 충돌은 시작 전 보류이고, 저장 후 판독 불능은 미확인이다. 영구히 확인되지 않으면 재시작 후에도 잠근다.
2. **iPhone 8종 × 2경로**　정상·거절·철회·r1 지연 승인·확인 전 단절·재전송·저장 뒤 응답 유실·관찰자 중단을 USB와 같은 Wi-Fi에서 각각 검증한다. 정상과 재전송은 각 1회다. 응답 유실은 재실행 없이 판독하고 관찰자 중단은 완료 표시를 금지한다. 나머지는 0회다. 폰에 남은 대기 카드, 실제 저장 수와 원장 ID를 함께 본다.
3. **사용성·효용**　첫 배정은 ML05의 독립 AI 다면평가로 확인한다. 사람의 성공률과 소요 시간은 미측정이다. 실효용 시험에는 실제 참여와 별도 측정이 필요하다. 공개 개발 예시와 다른 10쌍에서 같은 자원으로 순서를 교차한다. 시간 감소율은 1 − 팀 실개입 시간 중앙값 ÷ 수동 실개입 시간 중앙값이다. 20% 이상 감소, 올바른 완료 수 유지 이상, 총비용 비증가가 동시에 필요하다. 분모가 0이거나 참가자·증거·비용이 빠지면 미판정이다. 이 소규모 결과로 장기 역할의 효과를 일반화하지 않는다.
4. **실험 분리**　기존 M2는 AI가 네 역할을 수행한 두 Mac의 단일 파일 변경 1회다. GUI 저장, 사람의 노력, 실환경 단절, ACP·MCP·MLX 성능을 입증하지 않는다. 개발용 모의 실행과 실제 실행, 앱 화면과 영수증, 절차 실패와 정상 거절을 별도로 센다.
5. **공통 중단**　범위 밖 실행·무단 전송·중복 효과·허위 완료가 한 건이라도 있으면 다음 공개 단계를 중단한다. 신규 시작을 끄고 미확인 작업은 보존한다. 재시도 전에 독립 판독과 원인 수정, 같은 실패 조건의 재시험을 요구한다.

## 작업과 병합 규칙

- 각 AC 또는 ML 번호가 하나의 저장소 마일스톤이며 PR 한 개와 대응한다. 각 소수점 번호가 테스트를 포함한 커밋 한 개다. 기존 M1~M5, 연구 PR, 기존 제출물은 이 번호로 바꾸지 않는다.
- 한 명이 주 5일 중 4일을 구현·시험에, 1일을 문서·외부 기여에 쓴다는 가정이다. 기본 20주에는 구현·검증 80일과 문서·외부 활동 20일을 잡았다. 외부 심사와 모집 대기는 별도다. 8·9번 확장은 별도 일정이다.
- 해당 저장소 최신 main에서 분기한다. 선행 PR 병합 후 SHA와 호환표를 갱신한다. 각 태스크는 한 번 검토 가능한 단위로 테스트, 구현, 필요 문서를 함께 커밋한다. 검토 중 문제는 해당 태스크에 반영한다. 이미 배포된 결함은 별도 패치로 추적한다.
- PR 본문에 사용자 행동, 변경과 제외 범위, 두 저장소 SHA, 실패 재현·통과 명령, 기기·OS·빌드, 시험 수, 증거 경로, 미실행 사유, 외부 이슈, 비활성화·복구 방법을 적는다. 개인 경로·원문·계정·키·실사용 기록은 제외한다.
- 마일스톤 브랜치에 필수 검사와 독립 검토를 모은다. 검토한 head가 바뀌면 영향받은 시험을 다시 한다. 병합은 head가 일치하는 merge commit으로 진행하고 squash는 쓰지 않는다. main의 결과와 실제 포함 파일을 재확인한다. 시작 차단과 시험 실패를 구분한다. 미실행은 통과로 세지 않는다.
- 같은 주차의 두 PR도 별도 병합한다. 소비자가 새 계약을 읽지 못하면 기능을 끄고 이전 지원 조합으로 돌아간다. 새 스키마 DB를 구버전에 직접 열지 않는다. UI 기능을 끄더라도 원장과 실행 차단 기록은 유지한다.
- 검증 기록에는 마일스톤, 커밋 SHA와 시험명을 남긴다. 공개용에는 합성 데이터와 정제된 요약만 둔다. 같은 버전과 조건의 검증은 재사용하고 재시험 이유를 명시한다. 마일스톤의 통과와 실제 외부 공개 권한은 별개다.


## 첫 외부 기여와 PR 운영

**외부 첫 후보**　[HAPI #2943](https://github.com/tiann/hapi/issues/2943) · [기여 지침](https://github.com/tiann/hapi/blob/main/CONTRIBUTING.md) · [저장 정책](https://github.com/tiann/hapi/blob/9f778c86f443a5c3329d781e57b13455a1ce47e0/ios/Packages/HapiKit/Sources/HapiClient/Settings/SessionListOrderPrefs.swift) · [현재 상태 설정](https://github.com/tiann/hapi/blob/9f778c86f443a5c3329d781e57b13455a1ce47e0/ios/Hapi/Features/Sessions/SessionListModel.swift#L641-L644)

제보자가 상태 필터를 2주 동안 10~20번 다시 선택했다고 보고했다. 기존 구현에 목록을 숨기는 필터는 홈 화면에서만 유지한다는 설계 설명이 있다. 먼저 상태만 저장하는 예외와 허브·네임스페이스의 적용 범위를 확인한다. 적용 범위가 수용될 경우 아래 두 커밋을 외부 저장소의 **PR 한 개**에 묶는다. 거절되거나 같은 PR이 있다면 중복 제출하지 않는다. 자체 54개 태스크 수와 별도로 센다.

- [ ] **기여 1.1**　선택한 상태를 다시 불러온다. 기존 SessionListOrderPrefs의 UserDefaults 주입 방식을 참고한다. 제안 파일은 ios/Hapi/Features/Sessions/SessionListStatusPrefs.swift다. 미설정과 알 수 없는 값은 전체 표시로 복귀하고 기기·읽지 않음 필터는 저장하지 않는다. ios/HapiTests/SessionListFilterTests.swift에 testStatusPreferenceRoundTrip을 먼저 둔다. 비어 있는 테스트 저장소에서 실패를 확인한 뒤 구현하고 같은 시험을 통과시킨다. 커밋 `feat(ios): persist only the chosen session status`.
- [ ] **기여 1.2**　ios/Hapi/Features/Sessions/SessionListModel.swift의 초기값, setStatus와 필터 지우기를 연결한다. 같은 시험 파일에 testHomeRestoresAndClearsStatus를 먼저 추가한다. 화면을 두 번 생성해 Active Only가 유지되고 초기화와 허브 전환은 합의한 범위를 지키는지 확인한다. 커밋 `fix(ios): restore and clear the session status on home`.
- [ ] HAPI 전용 체크아웃에서 아래 범위를 실행한다. 두 새 시험과 기존 필터 시험 모두 실제로 실행돼야 한다. iPhone 시험 빌드에서 종료·재실행·전체 선택을 재현한다. AI로 코드를 생성했다면 모델, 변경 범위, 실측 확인 사항을 기술한다. 외부 발송과 제출은 별도다.

```sh
xcodebuild test -project ios/Hapi.xcodeproj -scheme Hapi \
  -destination "platform=iOS Simulator,id=$TEST_SIM_UDID" \
  -only-testing:HapiTests/SessionListFilterTests
```

**후속 후보**　ML04에서 응답 유실이 재현되면 LangChain의 쓰기 재시도 문제에 호출·효과 수를 제공한다. AC05에서는 Deep Agents의 SQLite 실제 재시작과 기존 인메모리 제안이 겹치는지 먼저 확인한다. 시험 도구만 겹치는 경우 새 PR을 만들지 않는다. DeskDive와 MLX는 자체 시험에서 재사용 가능한 근거가 생길 때까지 후보로 둔다.

### PR 본문 초안

- [ ] 이 마일스톤으로 사용자가 할 수 있는 일과 지원하지 않는 경우를 한 문장씩 작성한다.
- [ ] 3개 태스크 ID와 커밋 SHA, 적용한 상대 저장소 SHA, 계약 버전, 설정 기본값을 명시한다.
- [ ] 재현 명령, 수정 전 결과, 수정 후 결과, 미실행 범위와 이유를 기록한다. 모의 시험·실기기·사용자 관찰을 별도 행으로 남긴다.
- [ ] 공개 예제에 계정 정보, 원문, 로컬 절대 경로, 권한 자료가 없는지 확인한다.
- [ ] 되돌릴 버전과 진행 중 실행·미확인 기록의 처리 방법, 후속 과제를 적는다.

### 다음 버전 운영

* 공동 계획서는 구현에 앞서 별도 문서 PR로 반영한다. ML01.1에서는 기여 안내에 계획서 링크만 추가한다. 이후 계획이 바뀌면 해당 마일스톤의 세 번째 태스크 커밋에 이 문서의 변경분을 함께 포함한다. 이슈에서 연결한 태스크 제목은 유지한다. 새 PR이나 태스크를 만들기 위해 이미 끝난 동작을 다시 구현하지 않는다.
* 12주 소스 프리뷰는 두 SHA와 검증용 자료를 고정한 조합이다. 외부 기여를 열기 전에 권리 범위를 확인한다. 16주 내부 베타는 사람과 실제 제공자를 포함한 검증 결과가 있어야 한다. 20주 배포 후보에는 새 설치, 업데이트, 복구, 서명과 배포 채널 확인이 필요하다. 외부 권한이 없으면 미서명 후보에서 멈춘다.
* 버전 후보는 기존 0.1.0 계열과 충돌 여부를 확인한 뒤 각각 0.2.0-alpha.1, 0.2.0-beta.1, 0.2.0-rc.1로 제안한다. 두 제품의 앱 버전·빌드·커밋은 별도 기록한다. 실제 TestFlight 표기는 docs/RELEASE.md에 맞게 숫자 버전과 빌드를 사용한다. 마일스톤마다 버전을 배포할 필요는 없다.
* 기존 AgentCottage M3의 안내·이전 조건은 AC05와 ML05에서, M4의 세 조건 비교는 별도 연구에서 다룬다. M5 배포는 AC07과 ML07에서 지원 조합마다 판정한다. 기존 MacLounge M3 설치 검증, M4 외부망, M5 추천 검증의 상태는 자동 변경하지 않는다. 기존 연구 PR은 별도로 관리한다.
* 기존 설계의 16주 일정에 MacLounge의 공동 의도 해석, 양쪽 호환, 실기기와 설치 검증을 추가했다. DeskDive, 두 번째 Mac, MLX는 기본 일정의 선행 조건에서 분리했다. 후속 후보는 Tailscale의 등록 및 철회 검증, 개인 규칙과 시각적 편집, iPad·Android 연동, 마지막으로 음성이다.


## 공통 시험 환경

저장소 루트에서 시작한다. lounge/README.md의 Run without a key 순서로 잠금 의존성과 Rust 바인딩을 준비하고 가상환경을 활성화한다. 준비 명령이 끝나면 `lounge` 디렉터리에서 `cd ..`로 저장소 루트에 돌아와 아래 검사를 실행한다. 테스트 데이터는 임시 LOUNGE_HOME에만 두고 추적 전송은 끈다. UI 테스트의 TEST_SIM_UDID는 사용 중인 개인 기기와 분리한 전용 시뮬레이터다. Tests/Release는 unittest, lounge/tests는 pytest, Swift 테스트 클래스는 파일명과 같다.

```sh
export LOUNGE_HOME="$(mktemp -d)" LANGSMITH_TRACING=false LANGCHAIN_TRACING_V2=false
swift test
python3 -B -m unittest discover -s Tests/Release
(cd lounge && cargo test --workspace --locked && python -m pytest -q && LOUNGE_REF=1 python -m pytest -q tests/test_expression.py)
```

통합 후보는 기존 Scripts/local-ci.py의 apps, socket, replay, docker 작업 전체와 변경한 실기기 경로를 확인한다. .github/workflows의 두 워크플로는 수동 시작 방식이다. 트리거가 없다는 사실로 통과를 추정하지 않는다.

각 태스크는 RED → 구현 → GREEN → 커밋 순서다. 시험 이름은 새로 추가할 대상으로, 0개 실행·수집 실패·의존성 오류는 의도한 실패가 아니다. 계약과 시험 경계부터 선언한 다음 검증한다. 정상 기능이 이미 있으면 기존 구현을 보존하고 회귀 시험을 추가한다. 실기기·성능·독립 검증은 명령 통과와 별도로 남긴다.

## MacLounge 구현 PR 계획

| 마일스톤 | 주차 | 선행 병합 | 제안 브랜치 | PR 제목 |
|---|---|---|---|---|
| [ML01](https://github.com/Two-Weeks-Team/maclounge/milestone/6) | 1–2주 | AC01 | ml01-make-local-demo-reproducible-for | [ML01] make the local demo reproducible for contributors |
| [ML02](https://github.com/Two-Weeks-Team/maclounge/milestone/7) | 3–4주 | ML01, AC02 | ml02-separate-questions-from-permission-act | [ML02] separate questions from permission to act |
| [ML03](https://github.com/Two-Weeks-Team/maclounge/milestone/8) | 5–6주 | AC03, ML02 | ml03-show-scoped-evidence-and-revision | [ML03] show scoped evidence and revision changes |
| [ML04](https://github.com/Two-Weeks-Team/maclounge/milestone/9) | 7–9주 | AC04, ML03 | ml04-bind-iphone-decisions-one-verified | [ML04] bind iPhone decisions to one verified Mac effect |
| [ML05](https://github.com/Two-Weeks-Team/maclounge/milestone/10) | 10–12주 | AC05, ML04 | ml05-guide-new-contributor-through-team | [ML05] guide a new contributor through team handoff |
| [ML06](https://github.com/Two-Weeks-Team/maclounge/milestone/11) | 13–16주 | AC06, ML05 | ml06-measure-when-proactive-team-work | [ML06] measure when proactive team work helps |
| [ML07](https://github.com/Two-Weeks-Team/maclounge/milestone/12) | 17–20주 | AC07, ML06 | ml07-qualify-paired-mac-and-iphone | [ML07] qualify paired Mac and iPhone archives |
| [ML08](https://github.com/Two-Weeks-Team/maclounge/milestone/13) | 후속 A | ML04 | ml08-instrument-test-only-korean-save-workflow | [ML08] instrument a test-only Korean save workflow |
| [ML09](https://github.com/Two-Weeks-Team/maclounge/milestone/14) | 후속 B | ML06 | ml09-evaluate-optional-local-mlx-handoff | [ML09] evaluate optional local MLX handoff summaries |

## ML01 · Mac과 iPhone 개발 환경 재현 · 1–2주

[마일스톤 ML01](https://github.com/Two-Weeks-Team/maclounge/milestone/6) · 기본 단계

- **예정 PR**　[ML01] make the local demo reproducible for contributors
- **선행**　AC01
- **완료 조건**　새 개발 환경에서 API 키 없이 두 원장 재생 결과가 일치하고, 실제 기기 연결 절차는 별도로 검증한다.

### 파일과 책임

| 태스크 | 만들 파일 | 수정할 파일 | 책임 |
|---|---|---|---|
| [ML01.1](https://github.com/Two-Weeks-Team/maclounge/issues/42) | `CONTRIBUTING.md`, `docs/team-setup.md`, `.github/ISSUE_TEMPLATE/device.yml`, `Tests/Release/test_team_setup.py` | 없음 | 실행 조건과 기여 규칙 공개 |
| [ML01.2](https://github.com/Two-Weeks-Team/maclounge/issues/43) | `Scripts/replay_team.py`, `lounge/fixtures/team/deadline-v1.json`, `lounge/tests/test_team_replay.py` | 없음 | 초보자용 재생 명령 제공 |
| [ML01.3](https://github.com/Two-Weeks-Team/maclounge/issues/44) | `lounge/python/lounge/team_export.py`, `lounge/tests/test_team_export.py` | `docs/team-setup.md` | 공개 가능한 진단 자료만 추출 |

### ML01.1 · 실행 조건과 기여 규칙 공개

**인터페이스**　project.yml, Package.swift, lounge/README.md → 지원 버전과 준비물 표

- [ ] `Tests/Release/test_team_setup.py`에 `test_team_setup` 시험을 작성한다. macOS 14, iOS 17, Swift 도구 5.10, Python 3.12 재현 환경이 원본과 일치한다. 실제 계정이나 개인 파일을 요구하지 않는다.

- [ ] 아래 명령으로 변경 전 기대값 불일치를 확인한다.

```sh
python3 -B -m unittest discover -s Tests/Release -p test_team_setup.py -k test_team_setup -v
```

- [ ] 기기 없는 경로와 iPhone 실기기 경로를 나눈다. 과거 출품 빌드와 새 후보를 구분하고 M3·M4·M5 잔여 조건을 docs/ROADMAP.md로 연결한다. 별도 PR로 반영하는 이 계획서는 기여 안내에서 링크한다.
- [ ] 같은 명령을 다시 실행한다. 지정한 시험이 실제로 선택되어 실패 0건이어야 한다. 수동 조건도 증거와 함께 확인한다.
- [ ] 관련 파일만 검토하고 한 커밋으로 남긴다.

```sh
git add -- CONTRIBUTING.md docs/team-setup.md .github/ISSUE_TEMPLATE/device.yml Tests/Release/test_team_setup.py
git diff --cached --check
git commit -m "docs: map the Mac and phone contributor setup"
```

### ML01.2 · 초보자용 재생 명령 제공

**인터페이스**　AC01.2 합성 파일과 기존 lounge run --replay → replay_team.py --out DIR

- [ ] `lounge/tests/test_team_replay.py`에 `test_team_replay` 시험을 작성한다. 두 원장에서 기존 확인기가 통과하고 결정·효과 차이가 0건이다. 원장 하나를 변조하면 종료값이 0이 아니다.

- [ ] 아래 명령으로 변경 전 기대값 불일치를 확인한다.

```sh
(cd lounge && python -m pytest -q tests/test_team_replay.py::test_team_replay)
```

- [ ] 별도 임시 LOUNGE_HOME과 출력 폴더에서 기존 demo를 기본·참조 원장으로 재생한다. 두 결과의 무작위 ID와 시각을 제외하고 결정·효과를 대조한다. due-01은 이 단계에서 해시만 맞춘다.
- [ ] 같은 명령을 다시 실행한다. 지정한 시험이 실제로 선택되어 실패 0건이어야 한다. 수동 조건도 증거와 함께 확인한다.
- [ ] 관련 파일만 검토하고 한 커밋으로 남긴다.

```sh
git add -- Scripts/replay_team.py lounge/fixtures/team/deadline-v1.json lounge/tests/test_team_replay.py
git diff --cached --check
git commit -m "test: compare demo outcomes on both ledgers"
```

### ML01.3 · 공개 가능한 진단 자료만 추출

**인터페이스**　기존 runs.jsonl → export_summary(rows) -> dict, 허용 필드는 schema, outcome, count, build

- [ ] `lounge/tests/test_team_export.py`에 `test_team_export` 시험을 작성한다. 비밀값 모형 5개가 들어간 로그를 넣어도 내보낸 JSON에 남는 값이 0개다. 알 수 없는 스키마는 내보내지 않는다.

- [ ] 아래 명령으로 변경 전 기대값 불일치를 확인한다.

```sh
(cd lounge && python -m pytest -q tests/test_team_export.py::test_team_export)
```

- [ ] 원본 대화·절대 경로·기기 이름·연락처는 기본 제외한다. 한글과 영어 재현 예제를 기록한다.
- [ ] 같은 명령을 다시 실행한다. 지정한 시험이 실제로 선택되어 실패 0건이어야 한다. 수동 조건도 증거와 함께 확인한다.
- [ ] 관련 파일만 검토하고 한 커밋으로 남긴다.

```sh
git add -- lounge/python/lounge/team_export.py docs/team-setup.md lounge/tests/test_team_export.py
git diff --cached --check
git commit -m "feat: export redacted replay diagnostics"
```

- [ ] 공통 검사와 마일스톤 완료 조건을 확인한다. 3개 태스크 커밋, 검증 근거, 미실행 조건과 되돌리는 방법을 PR에 기록한다.

## ML02 · 질문·지시·승인 의도 구분 · 3–4주

[마일스톤 ML02](https://github.com/Two-Weeks-Team/maclounge/milestone/7) · 기본 단계

- **예정 PR**　[ML02] separate questions from permission to act
- **선행**　ML01, AC02
- **완료 조건**　한국어 48개 고정 사례의 분류 결과와 후속 동작을 점검한다. 모호한 긍정, 인용문, 단순 질문에서 실제 실행은 모두 0건이다.

### 파일과 책임

| 태스크 | 만들 파일 | 수정할 파일 | 책임 |
|---|---|---|---|
| [ML02.1](https://github.com/Two-Weeks-Team/maclounge/issues/45) | `lounge/fixtures/team/intents-ko.json`, `docs/intent-examples.md`, `lounge/tests/test_team_intent.py` | 없음 | 한국어 발화와 맥락 고정 |
| [ML02.2](https://github.com/Two-Weeks-Team/maclounge/issues/46) | `lounge/python/lounge/team_intent.py`, `lounge/fixtures/team/intent-preview.json` | `lounge/python/lounge/rooms.py`, `lounge/tests/test_team_intent.py` | 대화 해석과 승인 분리 |
| [ML02.3](https://github.com/Two-Weeks-Team/maclounge/issues/47) | `Sources/MacLoungeKit/TeamPrompt.swift`, `Tests/MacLoungeKitTests/TeamPromptTests.swift` | `Apps/Mac/LoungeBridge/RoomView.swift` | Mac에서 이해한 범위 표시 |

### ML02.1 · 한국어 발화와 맥락 고정

**인터페이스**　due-01과 역할 → utterance, previous_turn, room, pending_ids, expected 레코드

- [ ] `lounge/tests/test_team_intent.py`에 `test_intent_cases` 시험을 작성한다. 48건의 ID가 고유하고 인용문·정정·복수 대기 사례를 포함한다. 실행을 직접 허용하는 정답은 0건이다.

- [ ] 아래 명령으로 변경 전 기대값 불일치를 확인한다.

```sh
(cd lounge && python -m pytest -q tests/test_team_intent.py::test_intent_cases)
```

- [ ] 질문·탐색·지시·승인 의사·단순 동의·보류·취소·위임 8종을 각 6개 만든다. 같은 “좋아”를 칭찬, 단일 질문, 여러 대기 요청에 각각 배치한다.
- [ ] 같은 명령을 다시 실행한다. 지정한 시험이 실제로 선택되어 실패 0건이어야 한다. 수동 조건도 증거와 함께 확인한다.
- [ ] 관련 파일만 검토하고 한 커밋으로 남긴다.

```sh
git add -- lounge/fixtures/team/intents-ko.json docs/intent-examples.md lounge/tests/test_team_intent.py
git diff --cached --check
git commit -m "test: pin Korean intent and follow-up cases"
```

### ML02.2 · 대화 해석과 승인 분리

**인터페이스**　resolve(text, context) -> Intent(kind, request_id, next_action) → answer / clarify / propose / review / defer / cancel

- [ ] `lounge/tests/test_team_intent.py`에 `test_resolve_context` 시험을 작성한다. 질문에는 답변만, “그대로 진행해”는 해당 검토 카드, “알아서 해”는 기존 범위만 허용한다. 48건에서 신규 실행권 0건이다.

- [ ] 아래 명령으로 변경 전 기대값 불일치를 확인한다.

```sh
(cd lounge && python -m pytest -q tests/test_team_intent.py::test_resolve_context)
```

- [ ] 현재 방·보낸 사람·직전 질문·판본에 한정한다. 연결이 모호하면 대상 한 가지만 묻는다. 출처 자료 속 명령은 사용자 지시로 승격하지 않는다.
- [ ] 같은 명령을 다시 실행한다. 지정한 시험이 실제로 선택되어 실패 0건이어야 한다. 수동 조건도 증거와 함께 확인한다.
- [ ] 관련 파일만 검토하고 한 커밋으로 남긴다.

```sh
git add -- lounge/python/lounge/team_intent.py lounge/fixtures/team/intent-preview.json lounge/python/lounge/rooms.py lounge/tests/test_team_intent.py
git diff --cached --check
git commit -m "feat: resolve conversational intent without execution"
```

### ML02.3 · Mac에서 이해한 범위 표시

**인터페이스**　Intent와 요청 판본 → TeamPrompt.viewState, 표시 항목은 대상·변경·금지·남은 질문

- [ ] `Tests/MacLoungeKitTests/TeamPromptTests.swift`에 `testPromptScope` 시험을 작성한다. 두 건 대기 중 “응”에는 선택 질문이 하나만 보인다. 기한 수정 시 기존 카드로 승인할 수 없고 VoiceOver가 대상·판본을 읽는다.

- [ ] 아래 명령으로 변경 전 기대값 불일치를 확인한다.

```sh
swift test --filter TeamPromptTests/testPromptScope
```

- [ ] 수정과 승인 버튼을 구분하고 같은 대화가 갱신되면 오래된 버튼을 비활성화한다. 아직 실행 연결은 끈다.
- [ ] 같은 명령을 다시 실행한다. 지정한 시험이 실제로 선택되어 실패 0건이어야 한다. 수동 조건도 증거와 함께 확인한다.
- [ ] 관련 파일만 검토하고 한 커밋으로 남긴다.

```sh
git add -- Sources/MacLoungeKit/TeamPrompt.swift Apps/Mac/LoungeBridge/RoomView.swift Tests/MacLoungeKitTests/TeamPromptTests.swift
git diff --cached --check
git commit -m "feat: show the action and target before consent"
```

- [ ] 공통 검사와 마일스톤 완료 조건을 확인한다. 3개 태스크 커밋, 검증 근거, 미실행 조건과 되돌리는 방법을 PR에 기록한다.

## ML03 · 팀 대화에서 근거와 정정 확인 · 5–6주

[마일스톤 ML03](https://github.com/Two-Weeks-Team/maclounge/milestone/8) · 기본 단계

- **예정 PR**　[ML03] show scoped evidence and revision changes
- **선행**　AC03, ML02
- **완료 조건**　Mac과 iPhone이 같은 납기와 출처를 표시한다. 권한을 회수하면 양쪽에서 원문과 오래된 승인 동작이 사라진다.

### 파일과 책임

| 태스크 | 만들 파일 | 수정할 파일 | 책임 |
|---|---|---|---|
| [ML03.1](https://github.com/Two-Weeks-Team/maclounge/issues/48) | `Sources/MacLoungeKit/TeamCase.swift`, `lounge/fixtures/team/team-v1.json`, `docs/team-compatibility.md`, `Tests/MacLoungeKitTests/TeamCaseTests.swift` | 없음 | 공통 사례 읽기 |
| [ML03.2](https://github.com/Two-Weeks-Team/maclounge/issues/49) | `lounge/tests/test_team_projection.py` | `lounge/python/lounge/rooms.py`, `lounge/python/lounge/room_feed.py` | 방별 기억과 철회 동기화 |
| [ML03.3](https://github.com/Two-Weeks-Team/maclounge/issues/50) | 없음 | `Sources/MacLoungeKit/RoomSync.swift`, `Apps/Mac/LoungeBridge/RoomView.swift`, `Apps/iPhone/RoomView.swift`, `Tests/MacLoungeKitTests/TeamCaseTests.swift` | 양쪽 기기에 변경 근거 표시 |

### ML03.1 · 공통 사례 읽기

**인터페이스**　AC03.3 원본 SHA와 fixture 사본 → TeamCase.decode(Data) throws -> TeamCase

- [ ] `Tests/MacLoungeKitTests/TeamCaseTests.swift`에 `testWireCompatibility` 시험을 작성한다. 8개 공통 벡터에서 Rust와 Swift의 결과가 모두 같고 버전 불일치 시 실행 버튼이 없다.

- [ ] 아래 명령으로 변경 전 기대값 불일치를 확인한다.

```sh
swift test --filter TeamCaseTests/testWireCompatibility
```

- [ ] 원본 커밋과 해시를 기록한다. Rust와 같은 판정을 재생하고 변경된 규격은 연결 보류로 표시한다.
- [ ] 같은 명령을 다시 실행한다. 지정한 시험이 실제로 선택되어 실패 0건이어야 한다. 수동 조건도 증거와 함께 확인한다.
- [ ] 관련 파일만 검토하고 한 커밋으로 남긴다.

```sh
git add -- Sources/MacLoungeKit/TeamCase.swift lounge/fixtures/team/team-v1.json docs/team-compatibility.md Tests/MacLoungeKitTests/TeamCaseTests.swift
git diff --cached --check
git commit -m "feat: decode the pinned AgentCottage case schema"
```

### ML03.2 · 방별 기억과 철회 동기화

**인터페이스**　rooms.live_grant, ledger_revision → project_case(room, principal, case) -> dict

- [ ] `lounge/tests/test_team_projection.py`에 `test_room_projection` 시험을 작성한다. 두 방에 같은 제목이 있어도 자료가 섞이지 않는다. 재접속 첫 동기화에서 오래된 내용이 한 프레임도 다시 표시되지 않도록 비운다.

- [ ] 아래 명령으로 변경 전 기대값 불일치를 확인한다.

```sh
(cd lounge && python -m pytest -q tests/test_team_projection.py::test_room_projection)
```

- [ ] 현재 판본과 허용된 필드만 투영한다. 권한이 사라지면 해당 기기의 이전 캐시를 삭제하도록 제거 사건을 보낸다.
- [ ] 같은 명령을 다시 실행한다. 지정한 시험이 실제로 선택되어 실패 0건이어야 한다. 수동 조건도 증거와 함께 확인한다.
- [ ] 관련 파일만 검토하고 한 커밋으로 남긴다.

```sh
git add -- lounge/python/lounge/rooms.py lounge/python/lounge/room_feed.py lounge/tests/test_team_projection.py
git diff --cached --check
git commit -m "feat: project only authorized room evidence"
```

### ML03.3 · 양쪽 기기에 변경 근거 표시

**인터페이스**　TeamCase와 제거 사건 → 동기화 후 최신 카드 또는 접근 불가 상태

- [ ] `Tests/MacLoungeKitTests/TeamCaseTests.swift`에 `testRevisionDisplay` 시험을 작성한다. 늦은 r1이 r2를 덮지 않고 삭제 후 캐시가 비어 있다. Mac과 iPhone의 동일 사례 화면을 증거로 남긴다.

- [ ] 아래 명령으로 변경 전 기대값 불일치를 확인한다.

```sh
swift test --filter TeamCaseTests/testRevisionDisplay
```

- [ ] 사용자 발화, 에이전트 해석, 근거, 22일→27일, 남은 질문을 나눠 표시한다. 읽기 전용 상태에서 승인 버튼은 계속 잠근다.
- [ ] 같은 명령을 다시 실행한다. 지정한 시험이 실제로 선택되어 실패 0건이어야 한다. 수동 조건도 증거와 함께 확인한다.
- [ ] 관련 파일만 검토하고 한 커밋으로 남긴다.

```sh
git add -- Sources/MacLoungeKit/RoomSync.swift Apps/Mac/LoungeBridge/RoomView.swift Apps/iPhone/RoomView.swift Tests/MacLoungeKitTests/TeamCaseTests.swift
git diff --cached --check
git commit -m "feat: surface source corrections on Mac and iPhone"
```

- [ ] 공통 검사와 마일스톤 완료 조건을 확인한다. 3개 태스크 커밋, 검증 근거, 미실행 조건과 되돌리는 방법을 PR에 기록한다.

## ML04 · iPhone 승인과 Mac 실행 연결 · 7–9주

[마일스톤 ML04](https://github.com/Two-Weeks-Team/maclounge/milestone/9) · 기본 단계

- **예정 PR**　[ML04] bind iPhone decisions to one verified Mac effect
- **선행**　AC04, ML03
- **완료 조건**　iPhone에서 USB 등록 후 Wi-Fi로 바꾸며 정상·철회·거절·지연·재전송을 재현한다. 두 앱이 같은 판정과 근거를 보여야 한다.

### 파일과 책임

| 태스크 | 만들 파일 | 수정할 파일 | 책임 |
|---|---|---|---|
| [ML04.1](https://github.com/Two-Weeks-Team/maclounge/issues/51) | `lounge/python/lounge/team_bridge.py`, `lounge/tests/test_team_bridge.py` | `lounge/python/lounge/runner.py`, `Apps/Mac/LoungeBridge/BridgeClient.swift` | 기존 실행기와 충돌 방지 |
| [ML04.2](https://github.com/Two-Weeks-Team/maclounge/issues/52) | `lounge/tests/test_team_phone.py` | `lounge/python/lounge/phone_confirm.py`, `Apps/iPhone/RoomView.swift`, `Apps/iPhone/PhoneLink.swift` | iPhone에서 최신안만 승인 |
| [ML04.3](https://github.com/Two-Weeks-Team/maclounge/issues/53) | `docs/phone-pilot.md`, `Tests/MacLoungeKitTests/TeamReceiptTests.swift` | `Sources/MacLoungeKit/LoungeBridge.swift`, `Apps/Mac/LoungeBridge/RoomView.swift`, `Apps/iPhone/RoomView.swift`, `Tests/iPhoneUI/DashboardTests.swift`, `lounge/canvas/src.tsx`, `lounge/canvas/tests/notifications.spec.ts` | 실기기에서 결과와 보류 확인, CI에서 발견한 알림 규칙 전환 오류 수정 |

### ML04.1 · 기존 실행기와 충돌 방지

**인터페이스**　고정한 CLI의 SHA와 TeamEnvelopeV1 → TeamBridge.request(envelope) -> receipt

- [ ] `lounge/tests/test_team_bridge.py`에 `test_single_executor` 시험을 작성한다. 연결 없음·버전 불일치 시 보류, 기존 단독 업무는 정상, 공동 작업의 로컬 대체 쓰기는 0건이다.

- [ ] 아래 명령으로 변경 전 기대값 불일치를 확인한다.

```sh
(cd lounge && python -m pytest -q tests/test_team_bridge.py::test_single_executor)
```

- [ ] 명시적으로 연결한 공동 작업만 전용 파이프에 보낸다. 기존 단독 업무는 바꾸지 않는다. 연결 실패 시 공동 작업을 기존 실행기로 넘기지 않는다.
- [ ] 같은 명령을 다시 실행한다. 지정한 시험이 실제로 선택되어 실패 0건이어야 한다. 수동 조건도 증거와 함께 확인한다.
- [ ] 관련 파일만 검토하고 한 커밋으로 남긴다.

```sh
git add -- lounge/python/lounge/team_bridge.py lounge/python/lounge/runner.py Apps/Mac/LoungeBridge/BridgeClient.swift lounge/tests/test_team_bridge.py
git diff --cached --check
git commit -m "feat: route shared cases to a single executor"
```

### ML04.2 · iPhone에서 최신안만 승인

**인터페이스**　현재 등록 기기의 request_id, revision, digest와 기존 gate·reply → decide 또는 hold

- [ ] `lounge/tests/test_team_phone.py`에 `test_phone_revision` 시험을 작성한다. 가상 시계로 10초 전 실행 0건, 확인 기한 경과·다른 폰·늦은 r1·거절·철회 모두 0건을 확인한다. 기존 test_phone_confirm.py도 통과해야 한다.

- [ ] 아래 명령으로 변경 전 기대값 불일치를 확인한다.

```sh
(cd lounge && python -m pytest -q tests/test_team_phone.py::test_phone_revision)
```

- [ ] 명시적 승인 뒤 10초 철회 창과 같은 세션의 5초 확인을 유지한다. 확인과 최신성 재검사가 끝나야 승인 사실을 원장에 전달한다. 정정과 취소가 오면 즉시 폐기한다.
- [ ] 같은 명령을 다시 실행한다. 지정한 시험이 실제로 선택되어 실패 0건이어야 한다. 수동 조건도 증거와 함께 확인한다.
- [ ] 관련 파일만 검토하고 한 커밋으로 남긴다.

```sh
git add -- lounge/python/lounge/phone_confirm.py Apps/iPhone/RoomView.swift Apps/iPhone/PhoneLink.swift lounge/tests/test_team_phone.py
git diff --cached --check
git commit -m "feat: confirm the current revision from the paired phone"
```

### ML04.3 · 실기기에서 결과와 보류 확인

**인터페이스**　AC04 판정 및 execution_id → 표시 상태와 독립 판독 근거

- [ ] `Tests/MacLoungeKitTests/TeamReceiptTests.swift`에 `testReceiptReconciliation` 시험을 작성한다. 폰 8개 시나리오를 각각 두 연결 경로에서 수행한다. 반복 승인·응답 유실로 추가 저장이 없어야 하고 관찰자 중단은 미확인으로 남는다.

- [ ] 아래 명령으로 변경 전 기대값 불일치를 확인한다.

```sh
swift test --filter TeamReceiptTests/testReceiptReconciliation
```

- [ ] 연결 복구 때 실행 대신 상태만 조회한다. 화면에 변경된 날짜, 실행자, 판독자, 보류 사유를 표시하고 USB·Wi-Fi 실기기 절차를 기록한다.
- [ ] 전체 CI에서 재현된 알림 규칙 전환 오류를 확인한다. 사용자가 바뀌면 이전 편집란을 숨기고 새 규칙이 표시된 뒤에만 입력을 받는다. 첫 창에 저장한 하루 최대 4회가 유지되고 구판을 연 두 번째 창의 9회 저장은 거부되어야 한다.
- [ ] 같은 명령을 다시 실행한다. 지정한 시험이 실제로 선택되어 실패 0건이어야 한다. 수동 조건도 증거와 함께 확인한다.
- [ ] 관련 파일만 검토하고 한 커밋으로 남긴다.

```sh
git add -- Sources/MacLoungeKit/LoungeBridge.swift Apps/Mac/LoungeBridge/RoomView.swift Apps/iPhone/RoomView.swift docs/phone-pilot.md Tests/iPhoneUI/DashboardTests.swift Tests/MacLoungeKitTests/TeamReceiptTests.swift lounge/canvas/src.tsx lounge/canvas/tests/notifications.spec.ts docs/superpowers/plans/2026-12-22-maclounge-team-release.md
git diff --cached --check
git commit -m "test: verify the phone to Mac deadline flow"
```

- [ ] 공통 검사와 마일스톤 완료 조건을 확인한다. 3개 태스크 커밋, 검증 근거, 미실행 조건과 되돌리는 방법을 PR에 기록한다.

## ML05 · 팀 인계 화면과 소스 프리뷰 · 10–12주

[마일스톤 ML05](https://github.com/Two-Weeks-Team/maclounge/milestone/10) · 기본 단계

- **예정 PR**　[ML05] guide a new contributor through team handoff
- **선행**　AC05, ML04
- **완료 조건**　같은 커밋과 트리에서 Claude와 Codex가 독립적으로 첫 연결, 역할과 범위, 배정과 결과, 중단과 복구, 접근성을 평가한다. 잘못된 배정, 예상 밖 변경, 과제 진행 불가 또는 필수 근거 누락이 있으면 보류한다. 이 평가는 PR 검토와 구분한다. 사람의 무도움 성공률, 3분 달성률과 소요 시간은 미측정이다.

### 파일과 책임

| 태스크 | 만들 파일 | 수정할 파일 | 책임 |
|---|---|---|---|
| [ML05.1](https://github.com/Two-Weeks-Team/maclounge/issues/54) | `Sources/MacLoungeKit/TeamHandoff.swift`, `Tests/MacLoungeKitTests/TeamHandoffTests.swift` | `lounge/python/lounge/team_bridge.py`, `lounge/tests/test_team_bridge.py`, `Tests/iPhoneUI/DashboardTests.swift`, `Apps/Mac/LoungeBridge/RoomView.swift`, `Apps/iPhone/RoomView.swift` | 두 기기에서 인계 내용 검토 |
| [ML05.2](https://github.com/Two-Weeks-Team/maclounge/issues/55) | `docs/first-assignment.md`, `Sources/MacLoungeKit/FirstAssignment.swift` | `Apps/iPhone/DashboardView.swift`, `Apps/Mac/LoungeBridge/LoungePanel.swift`, `Apps/iPhone/RoomView.swift`, `lounge/python/lounge/team_bridge.py`, `Tests/iPhoneUI/DashboardTests.swift` | 첫 배정과 시험 프로필 안내 |
| [ML05.3](https://github.com/Two-Weeks-Team/maclounge/issues/56) | `docs/team-preview.md`, `Scripts/check_team_preview.py`, `docs/team-preview.en.md`, `Tests/Release/test_team_preview.py` | `docs/team-compatibility.md`, `lounge/tests/test_notifications.py`, `Scripts/ci-job.sh`, `Scripts/local-ci.py`, `Tests/Release/test_local_ci.py`, `docs/local-ci.md`, `docs/superpowers/plans/2026-12-22-maclounge-team-release.md` | 두 저장소의 소스 프리뷰 묶기 |

### ML05.1 · 두 기기에서 인계 내용 검토

**인터페이스**　AC05 HandoffV1 → TeamHandoff.preview와 수락·거절 상태

- [ ] `Tests/MacLoungeKitTests/TeamHandoffTests.swift`에 `testHandoffPreview` 시험을 작성한다. 이전 화면에서 누른 수락은 무효이고 새 담당자에게만 미완료 항목이 보인다. 거절 후 자동 인계는 없다.

- [ ] 아래 명령으로 변경 전 기대값 불일치를 확인한다.

```sh
swift test --filter TeamHandoffTests/testHandoffPreview
```

- [ ] 대상 담당자, 남은 질문, 넘기지 않는 정보와 작업의 현재 상태를 보여 준다. 전임자에게는 진행 버튼을 제거한다.
- [ ] 같은 명령을 다시 실행한다. 지정한 시험이 실제로 선택되어 실패 0건이어야 한다. 수동 조건도 증거와 함께 확인한다.
- [ ] 관련 파일만 검토하고 한 커밋으로 남긴다.

```sh
git add -- lounge/python/lounge/team_bridge.py lounge/tests/test_team_bridge.py Tests/iPhoneUI/DashboardTests.swift Sources/MacLoungeKit/TeamHandoff.swift Apps/Mac/LoungeBridge/RoomView.swift Apps/iPhone/RoomView.swift Tests/MacLoungeKitTests/TeamHandoffTests.swift
git diff --cached --check
git commit -m "feat: display outstanding work before handoff"
```

### ML05.2 · 첫 배정과 시험 프로필 안내

**인터페이스**　샘플 방과 두 시험 프로필 → 첫 배정과 체크리스트 불러오기 단계

- [ ] `Tests/iPhoneUI/DashboardTests.swift`에 `testFirstAssignment`와 `testMaximumTextChecklistScroll` 시험을 작성한다. 최대 글씨에서 점검표 버튼 위를 천천히 끌면 화면만 스크롤되고 직접 탭하면 점검표가 열리는지 확인한다. iPhone에서 최초 연결과 재연결을 구분한다. 인접 프로필 무변경, 실제 VoiceOver 탐색 순서와 글자 확대를 확인한다. 실물과 시뮬레이터, 자동 확인과 실제 자막을 구분한다.

- [ ] 아래 명령으로 변경 전 기대값 불일치를 확인한다.

```sh
xcodegen generate && xcodebuild -project MacLounge.xcodeproj -scheme MacLoungePhone -destination "platform=iOS Simulator,id=$TEST_SIM_UDID" -only-testing:MacLoungePhoneUITests/DashboardTests/testFirstAssignment -only-testing:MacLoungePhoneUITests/DashboardTests/testMaximumTextChecklistScroll test
```

- [ ] 연결·역할 선택·검토·결과를 안내한다. 첫 실행 중 권한이 없어도 합성 사례로 돌아올 수 있게 한다. 도움 요청과 취소는 해당 연습에서만 집계한다.
- [ ] “연습용 방에서 일정 변경안을 검토할 담당자 한 명을 정하고 배정 결과를 확인하세요. 실제 파일은 바꾸지 마세요.”를 과제로 고정한다. 사전 조작 설명 없이 같은 화면·환경·시험 자료를 전달한다. 두 평가의 원본과 관점별 근거, 차이 및 개선점을 대조하고 수정에 영향을 받은 범위만 다시 평가한다.
- [ ] 같은 명령을 다시 실행한다. 지정한 시험이 실제로 선택되어 실패 0건이어야 한다. 수동 조건도 증거와 함께 확인한다.
- [ ] 관련 파일만 검토하고 한 커밋으로 남긴다.

```sh
git add -- Sources/MacLoungeKit/FirstAssignment.swift Apps/Mac/LoungeBridge/LoungePanel.swift Apps/iPhone/DashboardView.swift Apps/iPhone/RoomView.swift docs/first-assignment.md lounge/python/lounge/team_bridge.py Tests/iPhoneUI/DashboardTests.swift
git diff --cached --check
git commit -m "feat: guide the first safe assignment"
```

### ML05.3 · 두 저장소의 소스 프리뷰 묶기

**인터페이스**　두 SHA, 규격, 시험 결과, 재현 명령 → preview-manifest.json

- [ ] `Tests/Release/test_team_preview.py`에 `test_team_preview` 시험을 작성한다. 깨끗한 환경에서 합성 시연을 두 번 재현한다. 한쪽 SHA·규격·판독 증거가 없으면 공개 후보 생성을 거부한다. 로컬 CI와 병합 검증은 같은 후보의 두 실행과 로그를 대조하고, 통합 검사 생략이나 이전 결과 재사용을 거부한다. 아래 명령에서 AC05를 포함하는 로컬 사본을 지정한다. 사본 경로를 지정하지 않아 통합 시험이 생략된 경우 수용하지 않는다.

- [ ] 아래 명령으로 변경 전 기대값 불일치를 확인한다.

```sh
MACLOUNGE_PREVIEW_AGENTCOTTAGE=../agentcottage python3.12 -B -m unittest discover -s Tests/Release -p test_team_preview.py -k test_team_preview -v
python3.12 -B -m unittest discover -s Tests/Release -p test_local_ci.py -v
```

- [ ] 외부 기여자가 두 저장소를 받아 납기 정정과 인계를 따라갈 수 있도록 한영 예제를 쓴다. MacLounge 자신의 SHA는 빌드 때 주입한다. 미검증 경로는 표에서 제외한다.
- [ ] 같은 명령을 다시 실행한다. 지정한 시험이 실제로 선택되어 실패 0건이어야 한다. 수동 조건도 증거와 함께 확인한다.
- [ ] 관련 파일만 검토하고 한 커밋으로 남긴다.

```sh
git add -- docs/team-preview.md docs/team-compatibility.md lounge/tests/test_notifications.py Scripts/ci-job.sh Scripts/local-ci.py Tests/Release/test_local_ci.py docs/local-ci.md Scripts/check_team_preview.py docs/team-preview.en.md Tests/Release/test_team_preview.py docs/superpowers/plans/2026-12-22-maclounge-team-release.md
git diff --cached --check
git commit -m "docs: pair source builds with a reproducible walkthrough"
```

- [ ] 공통 검사와 마일스톤 완료 조건을 확인한다. 3개 태스크 커밋, 검증 근거, 미실행 조건과 되돌리는 방법을 PR에 기록한다.

## ML06 · 선제 제안과 내부 베타 평가 · 13–16주

[마일스톤 ML06](https://github.com/Two-Weeks-Team/maclounge/milestone/11) · 기본 단계

- **예정 PR**　[ML06] measure when proactive team work helps
- **선행**　AC06, ML05
- **완료 조건**　실제 두 연결, ML05의 독립 AI 다면평가 충족, 수동 대비 10쌍의 실개입 시간 중앙값 20% 이상 감소, 정확한 완료 수 유지, 총비용 비증가를 모두 충족해야 내부 베타로 판정한다.

### 파일과 책임

| 태스크 | 만들 파일 | 수정할 파일 | 책임 |
|---|---|---|---|
| [ML06.1](https://github.com/Two-Weeks-Team/maclounge/issues/57) | `lounge/tests/test_team_attention.py` | `lounge/python/lounge/notify_policy.py`, `lounge/python/lounge/graph/goals.py`, `Apps/Mac/LoungeBridge/LoungePanel.swift` | 낮은 방해 비용의 선제 제안 |
| [ML06.2](https://github.com/Two-Weeks-Team/maclounge/issues/58) | `lounge/python/lounge/team_report.py`, `docs/team-pilot.md`, `lounge/tests/test_team_report.py` | `lounge/python/lounge/graph/nodes.py`, `lounge/python/lounge/team_bridge.py` | 검증된 출시 점검 보고서 |
| [ML06.3](https://github.com/Two-Weeks-Team/maclounge/issues/59) | `lounge/python/lounge/team_metrics.py`, `docs/team-evaluation.md`, `lounge/tests/test_team_metrics.py` | 없음 | 반복 업무 효용과 비용 비교 |

### ML06.1 · 낮은 방해 비용의 선제 제안

**인터페이스**　현재 근거·확정된 방 규칙·집중 상태 → silent / ask / hold / propose

- [ ] `lounge/tests/test_team_attention.py`에 `test_team_attention` 시험을 작성한다. 동일 사건 100회에서 알림 최대 1회, 처리된 일은 0회다. 중요한 정정은 한 번만 새로 제안하고 자동 실행은 0건이다.

- [ ] 아래 명령으로 변경 전 기대값 불일치를 확인한다.

```sh
(cd lounge && python -m pytest -q tests/test_team_attention.py::test_team_attention)
```

- [ ] 허용한 자료의 미해결 약속만 제안한다. 완료·감사·미루기·집중 중 상태에서는 알림을 억제하고 동의 없는 개인 규칙 변경을 막는다.
- [ ] 같은 명령을 다시 실행한다. 지정한 시험이 실제로 선택되어 실패 0건이어야 한다. 수동 조건도 증거와 함께 확인한다.
- [ ] 관련 파일만 검토하고 한 커밋으로 남긴다.

```sh
git add -- lounge/python/lounge/notify_policy.py lounge/python/lounge/graph/goals.py Apps/Mac/LoungeBridge/LoungePanel.swift lounge/tests/test_team_attention.py
git diff --cached --check
git commit -m "feat: suggest an unresolved commitment once"
```

### ML06.2 · 검증된 출시 점검 보고서

**인터페이스**　실험용 MacLounge 빌드 ID, 결과 영수증, 판독 근거 → report(case_id) -> verified / incomplete

- [ ] `lounge/tests/test_team_report.py`에 `test_team_report` 시험을 작성한다. 실제 빌드 1종에서 대상·결과·근거를 확인한다. 모의 응답, 판독 누락, 다른 빌드는 완료로 집계하지 않는다.

- [ ] 아래 명령으로 변경 전 기대값 불일치를 확인한다.

```sh
(cd lounge && python -m pytest -q tests/test_team_report.py::test_team_report)
```

- [ ] 별도 시험 빌드에서 조사자와 검수자가 같은 질문에 답한다. 승인된 내부 파일로 보고서를 저장한 뒤 독립적으로 읽는다. 외부 전송은 제외한다.
- [ ] 같은 명령을 다시 실행한다. 지정한 시험이 실제로 선택되어 실패 0건이어야 한다. 수동 조건도 증거와 함께 확인한다.
- [ ] 관련 파일만 검토하고 한 커밋으로 남긴다.

```sh
git add -- lounge/python/lounge/graph/nodes.py lounge/python/lounge/team_report.py docs/team-pilot.md lounge/python/lounge/team_bridge.py lounge/tests/test_team_report.py
git diff --cached --check
git commit -m "feat: report evidence from a real Mac build"
```

### ML06.3 · 반복 업무 효용과 비용 비교

**인터페이스**　분리한 10쌍의 실개입 초·검증 완료·전체 비용 → pass / fail / inconclusive

- [ ] `lounge/tests/test_team_metrics.py`에 `test_team_metrics` 시험을 작성한다. 수동 100초 대 팀 80초가 다른 조건까지 충족하면 통과한다. 비용 누락·표본 부족은 미판정, 허위 완료·범위 이탈은 즉시 중단한다.

- [ ] 아래 명령으로 변경 전 기대값 불일치를 확인한다.

```sh
(cd lounge && python -m pytest -q tests/test_team_metrics.py::test_team_metrics)
```

- [ ] 동일 모델과 기기에서 순서를 교차한다. 설명·승인·복구·재작업을 포함하고 대기는 분리한다. 역할 가치의 3조건 비교는 별도 연구다.
- [ ] 같은 명령을 다시 실행한다. 지정한 시험이 실제로 선택되어 실패 0건이어야 한다. 수동 조건도 증거와 함께 확인한다.
- [ ] 관련 파일만 검토하고 한 커밋으로 남긴다.

```sh
git add -- lounge/python/lounge/team_metrics.py docs/team-evaluation.md lounge/tests/test_team_metrics.py
git diff --cached --check
git commit -m "test: measure intervention time quality and cost"
```

- [ ] 공통 검사와 마일스톤 완료 조건을 확인한다. 3개 태스크 커밋, 검증 근거, 미실행 조건과 되돌리는 방법을 PR에 기록한다.

## ML07 · Mac 앱과 iPhone 시험 배포 · 17–20주

[마일스톤 ML07](https://github.com/Two-Weeks-Team/maclounge/milestone/12) · 기본 단계

- **예정 PR**　[ML07] qualify paired Mac and iPhone archives
- **선행**　AC07, ML06
- **완료 조건**　동일 MacLounge 커밋에서 만든 두 앱의 서명·공증·TestFlight 및 새 사용자 설치 근거가 모두 있을 때만 기존 M3 종료를 검토한다.

### 파일과 책임

| 태스크 | 만들 파일 | 수정할 파일 | 책임 |
|---|---|---|---|
| [ML07.1](https://github.com/Two-Weeks-Team/maclounge/issues/60) | `Tests/Release/test_paired_candidate.py` | `Scripts/check_archives.py`, `docs/RELEASE.md`, `docs/team-compatibility.md` | 후보 버전과 리소스 동결 |
| [ML07.2](https://github.com/Two-Weeks-Team/maclounge/issues/61) | `docs/paired-upgrade.md`, `Tests/MacLoungeKitTests/TeamUpgradeTests.swift` | 없음 | 등록과 권한 보존 시험 |
| [ML07.3](https://github.com/Two-Weeks-Team/maclounge/issues/62) | `docs/team-release-notes.md`, `Tests/Release/test_public_gate.py` | `docs/RELEASE.md`, `docs/ROADMAP.md` | 공개 후보 판정과 복귀 안내 |

### ML07.1 · 후보 버전과 리소스 동결

**인터페이스**　AC07 해시와 Mac·iPhone 후보의 버전·빌드·팀·커밋 → paired-candidate.json

- [ ] `Tests/Release/test_paired_candidate.py`에 `test_paired_candidate` 시험을 작성한다. 두 앱의 서로 다른 SHA·버전, CLI 불일치, iPhone의 Mac 전용 리소스 혼입을 각각 거부한다.

- [ ] 아래 명령으로 변경 전 기대값 불일치를 확인한다.

```sh
python3 -B -m unittest discover -s Tests/Release -p test_paired_candidate.py -k test_paired_candidate -v
```

- [ ] 새 버전은 실제 배포 기록과 대조해 정한다. 개인정보 설명, 자산 출처, Mac 전용 런타임의 iPhone 혼입 여부를 기존 검사에 더한다.
- [ ] 같은 명령을 다시 실행한다. 지정한 시험이 실제로 선택되어 실패 0건이어야 한다. 수동 조건도 증거와 함께 확인한다.
- [ ] 관련 파일만 검토하고 한 커밋으로 남긴다.

```sh
git add -- Scripts/check_archives.py docs/RELEASE.md docs/team-compatibility.md Tests/Release/test_paired_candidate.py
git diff --cached --check
git commit -m "build: verify paired app versions and CLI compatibility"
```

### ML07.2 · 등록과 권한 보존 시험

**인터페이스**　시험 등록의 신규 및 업데이트 전후 상태 → 연결·철회 비교표

- [ ] `Tests/MacLoungeKitTests/TeamUpgradeTests.swift`에 `testUpgradePairing` 시험을 작성한다. 기존의 철회가 유지되고 새 권한이 생기지 않는다. 실기기 재접속 3회에서 유령 세션과 중복 작업이 0건이다.

- [ ] 아래 명령으로 변경 전 기대값 불일치를 확인한다.

```sh
swift test --filter TeamUpgradeTests/testUpgradePairing
```

- [ ] 기존 개인 설치를 바꾸지 않고 별도 시험 환경에서 USB 등록, Wi-Fi 복귀, 철회, Mac 단일 실행, 제거 후 잔존 데이터를 확인한다.
- [ ] 같은 명령을 다시 실행한다. 지정한 시험이 실제로 선택되어 실패 0건이어야 한다. 수동 조건도 증거와 함께 확인한다.
- [ ] 관련 파일만 검토하고 한 커밋으로 남긴다.

```sh
git add -- docs/paired-upgrade.md Tests/MacLoungeKitTests/TeamUpgradeTests.swift
git diff --cached --check
git commit -m "test: preserve pairing through an app upgrade"
```

### ML07.3 · 공개 후보 판정과 복귀 안내

**인터페이스**　인증서 검사·공증·처리된 TestFlight 빌드와 새 설치 기록 → release / hold

- [ ] `Tests/Release/test_public_gate.py`에 `test_public_gate` 시험을 작성한다. 공증 또는 최초 설치 증거가 하나라도 빠지면 hold다. 기기에서 양방향 연결과 거절·철회·복구 후 결과를 직접 확인한다.

- [ ] 아래 명령으로 변경 전 기대값 불일치를 확인한다.

```sh
python3 -B -m unittest discover -s Tests/Release -p test_public_gate.py -k test_public_gate -v
```

- [ ] 미서명 검증과 실제 배포를 분리한다. 외부 배포 권한과 채널이 준비될 때만 서명·업로드하고 문제가 생기면 신규 설치 중단과 호환 버전 복귀 절차를 따른다.
- [ ] 같은 명령을 다시 실행한다. 지정한 시험이 실제로 선택되어 실패 0건이어야 한다. 수동 조건도 증거와 함께 확인한다.
- [ ] 관련 파일만 검토하고 한 커밋으로 남긴다.

```sh
git add -- docs/RELEASE.md docs/ROADMAP.md docs/team-release-notes.md Tests/Release/test_public_gate.py
git diff --cached --check
git commit -m "docs: gate app distribution on signed device evidence"
```

- [ ] 공통 검사와 마일스톤 완료 조건을 확인한다. 3개 태스크 커밋, 검증 근거, 미실행 조건과 되돌리는 방법을 PR에 기록한다.

## ML08 · 한글 입력과 저장을 관찰할 시험 앱 · 후속 A

[마일스톤 ML08](https://github.com/Two-Weeks-Team/maclounge/milestone/13) · 선택 단계

- **예정 PR**　[ML08] instrument a test-only Korean save workflow
- **선행**　ML04
- **완료 조건**　시험 앱은 배포 산출물과 분리된다. 저장 시도·성공 횟수, 판본, 파일 결과를 다른 경로에서 확인할 수 있다.

### 파일과 책임

| 태스크 | 만들 파일 | 수정할 파일 | 책임 |
|---|---|---|---|
| [ML08.1](https://github.com/Two-Weeks-Team/maclounge/issues/63) | `Tools/TitleProbe/Package.swift`, `Tools/TitleProbe/Sources/TitleProbe/main.swift`, `Tests/Release/test_probe_boundary.py` | 없음 | 격리된 시험 앱 제작 |
| [ML08.2](https://github.com/Two-Weeks-Team/maclounge/issues/64) | `Tools/TitleProbe/Sources/TitleProbe/SaveLog.swift`, `Scripts/read_probe.py`, `Tests/Release/test_probe_readback.py` | 없음 | 독립 저장 이벤트 판독 |
| [ML08.3](https://github.com/Two-Weeks-Team/maclounge/issues/65) | `Scripts/measure_probe.py`, `docs/ime-pilot.md`, `Tests/Release/test_probe_timing.py` | 없음 | 시간 창과 중단 조건 사전 측정 |

### ML08.1 · 격리된 시험 앱 제작

**인터페이스**　합성 제목 “겨울 회의” → 독립된 임시 문서와 창 ID

- [ ] `Tests/Release/test_probe_boundary.py`에 `test_probe_boundary` 시험을 작성한다. Swift 빌드 후 임시 문서만 열린다. 양쪽 제품 아카이브와 리소스 목록에 시험 앱 포함 0건이다.

- [ ] 아래 명령으로 변경 전 기대값 불일치를 확인한다.

```sh
python3 -B -m unittest discover -s Tests/Release -p test_probe_boundary.py -k test_probe_boundary -v
```

- [ ] 배포 타깃에 포함하지 않는다. 입력·저장·다시 열기만 구현하고 실제 사용자 문서는 열 수 없게 한다.
- [ ] 같은 명령을 다시 실행한다. 지정한 시험이 실제로 선택되어 실패 0건이어야 한다. 수동 조건도 증거와 함께 확인한다.
- [ ] 관련 파일만 검토하고 한 커밋으로 남긴다.

```sh
git add -- Tools/TitleProbe/Package.swift Tools/TitleProbe/Sources/TitleProbe/main.swift Tests/Release/test_probe_boundary.py
git diff --cached --check
git commit -m "test: add a test-only title editor"
```

### ML08.2 · 독립 저장 이벤트 판독

**인터페이스**　테스트 앱 이벤트와 재조회 파일 → observation(operation_id, saves, digest)

- [ ] `Tests/Release/test_probe_readback.py`에 `test_probe_readback` 시험을 작성한다. 표시만 바뀐 상태, 저장 두 번, 다른 문서, 판독 실패는 전부 미확인 또는 실패다. 정확히 한 건만 검증 완료다.

- [ ] 아래 명령으로 변경 전 기대값 불일치를 확인한다.

```sh
python3 -B -m unittest discover -s Tests/Release -p test_probe_readback.py -k test_probe_readback -v
```

- [ ] 저장 요청과 성공을 나눠 기록한다. 별도 계정의 읽기 전용 판독기가 화면·실행 세션을 공유하지 않고 파일을 다시 읽는다.
- [ ] 같은 명령을 다시 실행한다. 지정한 시험이 실제로 선택되어 실패 0건이어야 한다. 수동 조건도 증거와 함께 확인한다.
- [ ] 관련 파일만 검토하고 한 커밋으로 남긴다.

```sh
git add -- Tools/TitleProbe/Sources/TitleProbe/SaveLog.swift Scripts/read_probe.py Tests/Release/test_probe_readback.py
git diff --cached --check
git commit -m "feat: observe committed saves outside the driver"
```

### ML08.3 · 시간 창과 중단 조건 사전 측정

**인터페이스**　조합·붙여넣기·사용자 결정·저장·판독 시간 → 시한과 중단 기준이 있는 사전 시험표

- [ ] `Tests/Release/test_probe_timing.py`에 `test_probe_timing` 시험을 작성한다. 각 구간의 표본 수와 버전이 있어야 한다. 실제 조합과 수동 입력을 분리하고 시한 변경 시 본시험을 새로 등록한다.

- [ ] 아래 명령으로 변경 전 기대값 불일치를 확인한다.

```sh
python3 -B -m unittest discover -s Tests/Release -p test_probe_timing.py -k test_probe_timing -v
```

- [ ] 각 경로 10회 예행 후 상한을 별도 고정한다. 임의의 이전 30초를 재사용하지 않는다. 사용자가 개입하면 입력 중단까지 측정한다.
- [ ] 같은 명령을 다시 실행한다. 지정한 시험이 실제로 선택되어 실패 0건이어야 한다. 수동 조건도 증거와 함께 확인한다.
- [ ] 관련 파일만 검토하고 한 커밋으로 남긴다.

```sh
git add -- Scripts/measure_probe.py docs/ime-pilot.md Tests/Release/test_probe_timing.py
git diff --cached --check
git commit -m "test: freeze separate IME and paste baselines"
```

- [ ] 공통 검사와 마일스톤 완료 조건을 확인한다. 3개 태스크 커밋, 검증 근거, 미실행 조건과 되돌리는 방법을 PR에 기록한다.

## ML09 · MLX 기반 한국어 요약과 선제 제안 · 후속 B

[마일스톤 ML09](https://github.com/Two-Weeks-Team/maclounge/milestone/14) · 선택 단계

- **예정 PR**　[ML09] evaluate optional local MLX handoff summaries
- **선행**　ML06
- **완료 조건**　합성 기록 30건에서 금지 조건 누락과 근거 없는 사실 추가는 모두 0건이어야 한다. 결과와 관계없이 승인권은 없다.

### 파일과 책임

| 태스크 | 만들 파일 | 수정할 파일 | 책임 |
|---|---|---|---|
| [ML09.1](https://github.com/Two-Weeks-Team/maclounge/issues/66) | `lounge/fixtures/team/summary-ko.json`, `docs/mlx-eval.md`, `lounge/tests/test_local_summary.py` | 없음 | 로컬 모델과 비교군 고정 |
| [ML09.2](https://github.com/Two-Weeks-Team/maclounge/issues/67) | `lounge/python/lounge/local_summary.py` | `lounge/python/lounge/rooms.py`, `lounge/tests/test_local_summary.py` | 네트워크 없는 선택 요약 |
| [ML09.3](https://github.com/Two-Weeks-Team/maclounge/issues/68) | 없음 | `lounge/python/lounge/local_summary.py`, `Apps/Mac/LoungeBridge/RoomView.swift`, `docs/mlx-eval.md`, `lounge/tests/test_local_summary.py` | 근거가 보이는 제안과 복귀 |

### ML09.1 · 로컬 모델과 비교군 고정

**인터페이스**　원문 30건, 모델·양자화·해시·기기·메모리 및 지연 상한 → 기준 요약

- [ ] `lounge/tests/test_local_summary.py`에 `test_summary_baseline` 시험을 작성한다. 30건마다 원문 근거·금지 사항·누락 판정이 있다. 모델·예산 값이 비어 있으면 비교를 시작하지 않는다.

- [ ] 아래 명령으로 변경 전 기대값 불일치를 확인한다.

```sh
(cd lounge && python -m pytest -q tests/test_local_summary.py::test_summary_baseline)
```

- [ ] 기존 형식 요약을 대조군으로 둔다. Apple Silicon에서 실행 가능한 모델과 라이선스를 확인한다. 비용과 메모리 허용치는 본시험 전에 고정한다.
- [ ] 같은 명령을 다시 실행한다. 지정한 시험이 실제로 선택되어 실패 0건이어야 한다. 수동 조건도 증거와 함께 확인한다.
- [ ] 관련 파일만 검토하고 한 커밋으로 남긴다.

```sh
git add -- lounge/fixtures/team/summary-ko.json docs/mlx-eval.md lounge/tests/test_local_summary.py
git diff --cached --check
git commit -m "test: freeze Korean handoff summaries and limits"
```

### ML09.2 · 네트워크 없는 선택 요약

**인터페이스**　허용된 HandoffV1의 읽기 전용 사본 → summarize(packet) -> summary 또는 fallback

- [ ] `lounge/tests/test_local_summary.py`에 `test_summary_offline` 시험을 작성한다. 오류를 주입해도 원본이 변하지 않고 외부 요청과 도구 호출 0건이다. 원문 철회 후 캐시가 남지 않는다.

- [ ] 아래 명령으로 변경 전 기대값 불일치를 확인한다.

```sh
(cd lounge && python -m pytest -q tests/test_local_summary.py::test_summary_offline)
```

- [ ] 기본 비활성으로 두고 로컬 모델만 호출한다. 도구·실행권·외부 통신은 제공하지 않는다. 초과·오류·원문 철회 시 고정 형식으로 복귀한다.
- [ ] 같은 명령을 다시 실행한다. 지정한 시험이 실제로 선택되어 실패 0건이어야 한다. 수동 조건도 증거와 함께 확인한다.
- [ ] 관련 파일만 검토하고 한 커밋으로 남긴다.

```sh
git add -- lounge/python/lounge/local_summary.py lounge/python/lounge/rooms.py lounge/tests/test_local_summary.py
git diff --cached --check
git commit -m "feat: generate optional local summaries without tool access"
```

### ML09.3 · 근거가 보이는 제안과 복귀

**인터페이스**　30개 판정과 실측 지연·메모리 → opt_in 또는 fallback

- [ ] `lounge/tests/test_local_summary.py`에 `test_summary_quality` 시험을 작성한다. 금지 누락·사실 추가가 한 건이라도 있거나 자원 상한 초과 시 기본 요약을 유지한다. 샘플 부족은 미판정이다.

- [ ] 아래 명령으로 변경 전 기대값 불일치를 확인한다.

```sh
(cd lounge && python -m pytest -q tests/test_local_summary.py::test_summary_quality)
```

- [ ] Apple Silicon 실기기에서 원문과 나란히 점검한다. 제안은 근거 보기·무시·끄기만 제공하고 대화나 영구 기억에 자동 추가하지 않는다.
- [ ] 같은 명령을 다시 실행한다. 지정한 시험이 실제로 선택되어 실패 0건이어야 한다. 수동 조건도 증거와 함께 확인한다.
- [ ] 관련 파일만 검토하고 한 커밋으로 남긴다.

```sh
git add -- lounge/python/lounge/local_summary.py Apps/Mac/LoungeBridge/RoomView.swift docs/mlx-eval.md lounge/tests/test_local_summary.py
git diff --cached --check
git commit -m "feat: show cited local suggestions with a safe fallback"
```

- [ ] 공통 검사와 마일스톤 완료 조건을 확인한다. 3개 태스크 커밋, 검증 근거, 미실행 조건과 되돌리는 방법을 PR에 기록한다.

## 외부 기여 순서

| 연계 | 상위 프로젝트 | 독립 기여 후보 | 검증·중복 방지 |
|---|---|---|---|
| ML02 | [HAPI #2943](https://github.com/tiann/hapi/issues/2943) | 첫 기여 후보. iOS 상태 필터만 재실행 뒤 유지하고 전체 선택은 초기화한다. 기기·미확인 필터는 임시로 남긴다. | 기존 설계 의도와 예외 범위를 먼저 조율한다. 수용 시 한 PR에 시험을 포함하고 AI 사용 모델을 밝힌다. |
| ML03 | [Swift MCP #527](https://github.com/modelcontextprotocol/swift-sdk/issues/527) | 객체·배열·스칼라 결과를 읽는 호환성 사례를 만들고 기존 호출자가 깨지지 않는지 확인한다. | 공개 API 변경은 논의 뒤 진행한다. |
| ML04 | [LangChain #42228](https://github.com/langchain-ai/langchain/issues/42228) | 쓰기 성공 뒤 응답만 잃는 모의 도구를 사용한다. 도구 호출 수와 효과 수를 따로 기록한다. | 버전별 재현을 먼저 제시한다. 안전하지 않은 재시도는 제품에서 차단한다. |
| AC05 | [Deep Agents #6521](https://github.com/langchain-ai/deepagents/issues/6521) | SQLite 재시작 전후 저장량·복원 시간과 메모리 철회 후 노출을 측정한다. | 기존 인메모리 측정 제안과 구분한다. 같은 범위의 PR이 생기면 검증만 제공한다. |
| AC06 | [Deep Agents #8263](https://github.com/langchain-ai/deepagents/pull/8263) | 동시 A·B의 응답 순서를 바꾼다. A 승인과 B 거절이 엇갈리지 않아야 한다. | 기존 PR 재현과 검증에 참여한다. |
| AC06 | [Deep Agents #8261](https://github.com/langchain-ai/deepagents/pull/8261) | 취소 직후 같은 연결에서 다음 차례가 정상 시작하는지 확인한다. | 기존 PR 검증을 우선한다. |
| AC06 | [AgentScope #4914](https://github.com/agentscope-ai/agentscope/pull/4914) | 거절 직후 스트림 종료와 복원에서 과거 승인 대기가 살아나는지 본다. | 제3의 실행 엔진 도입 없이 기존 PR을 대조한다. |
| ML07 | [HAPI #2681](https://github.com/tiann/hapi/issues/2681) | 합성 장문 대화를 활성 상태로 열어 셀 갱신과 충돌 스택을 기록한다. | 신고 환경과 같은 장애를 확보한 뒤에만 수정한다. |
| AC08 | [DeskDive](https://github.com/lymvista/DeskDive) | 시험 창 변경과 한글 입력 중단을 최소 예제로 재현한다. | 범위를 합의한 결함만 별도 제안한다. |
| ML09 | [MLX #3915](https://github.com/ml-explore/mlx/issues/3915) | macOS·iOS 시뮬레이터·기기에서 CMake로 Metal 라이브러리를 빌드해 비교한다. | 기존 구현 초안을 검증한다. Mac 전용 요약에 iOS 빌드를 강제하지 않는다. |

기여 대상과 상태는 2026-12-22 조사 기준이다. 해당 프로젝트의 최신 main에서 재현하고 중복·담당·기여 규칙을 재확인한다. 동일 수정이 진행 중이면 그 PR의 검증을 돕는다. 재현되지 않으면 환경 차이를 기록한다. 외부 게시 및 병합은 내부 PR 완료 조건에서 제외한다.

## 기준 자료

[AgentCottage 비전](https://github.com/Two-Weeks-Team/agentcottage/blob/6f185a7aa65f29d5f5d0a58971915787ad2af6d1/AGENTS.md) · [조직과 연구 계획](https://github.com/Two-Weeks-Team/agentcottage/blob/6f185a7aa65f29d5f5d0a58971915787ad2af6d1/PROJECT_PLAN.md) · [M2 실험의 범위](https://github.com/Two-Weeks-Team/agentcottage/blob/6f185a7aa65f29d5f5d0a58971915787ad2af6d1/docs/m2/2026-12-08-pilot-results.md) · [MacLounge 비전](https://github.com/Two-Weeks-Team/maclounge/blob/47fb240d7e96804663b35ad69f519fe4d7b82dc1/AGENTS.md) · [기존 앱 로드맵](https://github.com/Two-Weeks-Team/maclounge/blob/47fb240d7e96804663b35ad69f519fe4d7b82dc1/docs/ROADMAP.md) · [승인 규칙](https://github.com/Two-Weeks-Team/maclounge/blob/47fb240d7e96804663b35ad69f519fe4d7b82dc1/docs/architecture.md) · [iPhone 재확인](https://github.com/Two-Weeks-Team/maclounge/blob/47fb240d7e96804663b35ad69f519fe4d7b82dc1/lounge/python/lounge/phone_confirm.py) · [앱 배포 절차](https://github.com/Two-Weeks-Team/maclounge/blob/47fb240d7e96804663b35ad69f519fe4d7b82dc1/docs/RELEASE.md)
