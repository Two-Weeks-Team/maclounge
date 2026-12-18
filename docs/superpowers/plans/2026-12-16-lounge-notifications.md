# MacLounge #32 알림 판단 구현 계획

> #32의 핵심 6개와 지원 5개 모두 제품 인수 대상이다. [해커톤 요건과 기술별 인수표](2026-12-16-lounge-hackathon.md)의 H0~H5와 T01~T10을 기준으로 아래 작업을 실행한다.

> **For agentic workers** · superpowers:executing-plans로 한 단계씩 구현하고 검증한 커밋에서만 체크한다.

**목표**　한 사람의 바뀐 약속을 놓치지 않고 근거 있는 다음 행동을 먼저 준비한다. 해결된 일을 다시 묻거나 원문에 없는 사실로 승인받지 않는다.

**구조**　Mac 원장이 최신 판본과 승인 권한을 판정한다. Deep Agents가 허용된 원문과 이전 상태를 읽고 판단을 제안한다. Mac과 iPhone은 같은 판정 키와 철회를 반영한다. 기존 타이머·방·캔버스·정책 개선 경로를 재사용한다.

**기술**　Python 3.12, Rust stable, SQLite, LangChain, Deep Agents, LangGraph, LangSmith, Agent Skills, AgentEvals, MCP, Middleware, Zod, Agentic RAG, Sandbox, SwiftUI, React와 Playwright. [설계](../specs/2026-12-15-lounge-design.md) · [팀](../specs/2026-12-15-lounge-team.md) · [계약](2026-12-15-lounge-contracts.md) · [10단계](2026-12-15-lounge.md) · [인수](2026-12-15-lounge-delivery.md) · [실행](../../../lounge/README.md) · [증거](../../../lounge/EVIDENCE.md)

## 범위와 기준

2026-12-16 KST. 개발 착수 승인 후 추가한 [로드맵](../../ROADMAP.md) #32의 현재 수용 기준이다. 이전 문서의 날짜별 평가·점수·GO는 해당 시점에 한정한다. P0 → P1 → P2 모두 구현 대상이다. #34의 최초 알림 검수 기준은 `94a0009f2ea9c4e9833ca80f6ce9fd85a698142e`다. #34 수정본과 알림 구현본은 별도 SHA로 재검증한다. 계획 커밋은 구현 수용 근거가 아니다.

[공식 공고](https://aifactory.page/community?event=langchain-personal-agent-hackathon-26h2)의 [판단 순서](https://aifactory.page/images/events/tyri-decision.svg)와 [구조](https://aifactory.page/images/events/tyri-architecture.svg)를 대조했다. 타이리는 참고 사례다. 유용성 30은 쓰는 초안과 전후 비교, 정확성 25는 변경·침묵·반례, 완수 20은 실제 도구 기록과 재현, 개인화 15는 규칙 전후와 예외, 통제 10은 승인·거절·취소·결과로 검증한다. 각 배점은 심사 결과를 보장하지 않는다.

| 관문 | 현재 확인한 차이 | 구현 및 합격 기준 | 기존 단계 |
|---|---|---|---|
| P0 A 원문 근거 | 모의 답변의 900만원 승인 문구 노출 | 카드·초안·편집·승인·효과에서 미확인 주장 0 | 2·3·4 |
| P0 B 변경·침묵 | 판본 비교 있음. 감사 메일도 모델 진입 | 단순 입력 호출 0, 무효 판본의 알림·효과 0 | 1·2 |
| P0 C 집중·긴급 | 본문만으로 마감 누락, 고양이 긴급 값 누락 | 유효 긴급 1회, 잠금 노출 0, 종료 요약 최대 1회 | 5 |
| P0 D 기록 | R01~09 합성 재생 있음. 새 반례와 앱 경로 미확인 | 사건부터 실제 호출·최종 결과까지 원장 대조 | 4·5 |
| P1 E 맥락 | 메시지 연결 있음. 채널 간 동일 사실 검증 필요 | 중복 0, 다른 업무 오병합 0, 정정 누락 0 | 1·6·7 |
| P1 F 경로 | 역할과 연결 설정 있음. 난도·한도 검증 필요 | 승격 사유와 사용량, 권한·예산 초과 호출 0 | 6·7·8 |
| P1 G 전달 | 집중 종료 시 보류 제목을 일괄 표시 | 개인 시간표·직접 질문·재시작·철회 시험 | 5·8 |
| P2 H 정책 | 흐름 편집과 개선 있음. 알림 정책 전후 미확인 | 사용자별 미리보기·승인·복원·실측 | 3·8·10 |
| P2 I 충돌 | 방별 응답 있음. 충돌 재질문 방지 미확인 | 최신 근거 우선, 불명확한 쟁점당 질문 최대 1회 | 6·7·10 |

## 11개 기술의 통합 순서

[설계와 책임](../specs/2026-12-16-lounge-langchain-design.md) · [기술별 구현과 시험](2026-12-16-lounge-langchain.md) · [검증 이력](../../../lounge/EVIDENCE.md)

각 단계에서 같은 사건과 판본을 사용한다. A~I는 사용자가 확인할 동작이고, 아래의 1~7은 그 동작을 입증할 구현 항목이다. 공통 기반을 한 번 구축하고 단계별로 확장한다.

| 순서 | 구현과 시험 | 통과 조건 |
|---|---|---|
| P0 A~D | T02~T03에서 Sandbox·Middleware·MCP와 호출 기록을 고정하고 1에서 외부 추적 기본 차단 → 2에서 LangChain 도구와 근거 계약 → T04~T05에서 Agent Skills와 3의 Deep Agents·Agentic RAG 조사 선택 → T06에서 4의 LangGraph 승인·재개와 Zod 편집 검증 → T07에서 5의 AgentEvals·LangSmith 로컬 평가 | 정정·회신·감사·긴급·거절과 R01~09를 두 원장에서 재현한다. 실행을 마치고 고정한 관측값만 별도 프로세스에서 평가한다. 잘못된 승인과 실행 누락을 탐지하고 네트워크 연결 시도는 0건이어야 한다. 실제 추론은 신규 사례별로 별도 검증한다. |
| P1 E~G | 2~4를 대화 맥락·비용·기기 전달까지 확대 → 6에서 내보내기 금지와 중복·재시도 시험 → 비교 기준 고정. 허용된 환경의 원격 비교는 T08 뒤 T09에서 수행 | 같은 사실을 한 번만 전달하고 철회·만료 이후 호출은 0건이다. 결과를 확인할 수 없으면 재전송하지 않는다. 로컬 모의 검증과 원격 실험·피드백의 판정을 분리한다. |
| P2 H~I | 3의 독립 검토를 의견 충돌에 적용 → 7에서 개인별 정책 미리보기·승인·복원 → T08에서 5의 회귀 평가 반복 → T09에서 6의 원격 비교 | 실제 모델의 개선 또는 유지 결정, 중요한 약속 예외, 동시 수정 충돌과 복원을 확인한다. 사람의 판정과 모델 제안을 구분해 기록한다. |

11개 기술의 최종 수용에는 동일한 후보 버전에서 각 항목을 입증해야 한다. 실제 모델이나 원격 실험이 미실시라면 해당 항목과 전체 통합 완료 판정을 보류하고, 독립적으로 검증할 수 있는 구현을 계속한다. 허용되지 않은 계정·비용·외부 업로드로 대체하지 않는다.

## 공통 제약과 기본 정책

[내장 SSD 알림](../specs/2026-12-17-storage-pressure.md)은 같은 A~I 관문을 사용한다. 아래 30분 조건은 일정·약속에 적용한다. 디스크는 절대값과 15·10·5·2% 단계, 신뢰 가능한 24시간 소진 예측, 작업 전 필요량으로 판단한다. P0에서 표본·판본·권한·회복을 확인하고 P1에서 Mac과 iPhone 중 한 경로에 전달한다. P2에서 개인 기준과 예외를 미리 보고 복원한다. [S01~S08](2026-12-17-storage-pressure.md)의 긴급 경고도 잠금·거부를 우회하거나 자동 정리를 허용하지 않는다.

- 관찰·외부 전송 기본 꺼짐. 등록 기기와 허용한 계정·방·필드만 읽는다. 검증은 합성 자료와 모의 수신처에 한정한다. 실제 외부 효과는 내용·대상·판본별 승인과 취소 유예를 유지한다. 권한 회수·잠금·거절은 긴급보다 우선한다.
- 최근 72시간 안의 같은 대화에서 최대 20건을 읽는다. 긴 주말 뒤에도 미결 약속의 최신 정정·해결 상태와 직전 알림 키는 창 밖에서 별도 조회한다. 72시간은 문맥 범위이며 원문 보존 기한이나 알림 유효 기간으로 쓰지 않는다.
- 3일 이내 마감은 검토 후보로 넣는다. 하루 중 불필요한 방해를 줄이기 위해 남은 시간이 0초 초과 30분 이하인 명시된 마감·일정 또는 사용자가 예외로 지정한 중요 약속만 즉시 알린다. 시각은 수신 시점과 원본 시간대를 기준으로 고정한다. 지난 일정·날짜만 있는 입력·인용·부정·폐기는 긴급으로 추정하지 않는다.
- 25분 집중 신호 유지. 개인별 긴급 예외를 끌 수 있다. 묶음은 기기 현지 09시·13시·18시 기본 3회로 오전·오후 시작과 업무 종료 전에 확인하고 시간·횟수·끄기를 지원한다. 집중 해제 시 같은 키를 브리핑에서 다시 알리지 않는다. 직접 질문은 이 대기열을 거치지 않는다.
- ChatGPT 기본 수행, Claude 리더 검토, Muse 경과 안내. 지목한 대상과 허용된 연결을 지키며 API나 다른 계정으로 자동 우회하지 않는다. 목표당 외부 발언 6회, 동시 2개, 깊이 1, 90초와 별도 과금 0원 유지. 한 판단에 최초 1회와 승격 1회 이내로 경로를 고른다. 도구 반환 후의 추론까지 호출 수와 입력량에 합산한다. 입력 누계 기본 32 KiB로 제한하고 초과 시 필요한 자료만 다시 요청한다. 음성·이미지·첨부는 권한과 용량을 확인할 때만 사용한다.
- 재검토할 경계는 A의 금액은 같으나 부정된 승인, B의 검사와 실행 사이 정정, C의 잠금 중 철회, E의 다른 계정 동명 약속, H의 두 기기 동시 정책 수정이다. 아래 시험에 각각 포함한다.

## 실행 순서

각 항목은 해당 위치에 실패 시험을 추가하고 아래 명령으로 실패 이유를 확인한 뒤 제품 경로를 수정한다. 같은 명령으로 통과를 확인하고 해당 파일만 커밋한다. 이름은 제안이며 기존 인터페이스를 재사용하면 실제 경로와 시험 이름을 표에 반영한다. Python 명령은 가상환경에서 `lounge/` 기준이다. 새 원장 시험은 ref와 rust 양쪽을 매개변수로 강제한다. Swift 명령은 저장소 루트에서 실행한다.

### P0 · 먼저 제안해도 되는가

- [ ] **A · 근거 검증**　`tests/test_claims.py`에 `test_unsupported_claim_never_surfaces`를 둔다. “다음 회의에서 제안서를 검토해 주세요.”에 “고객이 900만원을 승인했습니다.”를 주입한다. 제목·한 줄·질문·초안·승인·편집·효과에서 노출과 실행이 모두 0이어야 한다. 날짜, 통화, 수신자, 담당자 교체와 ‘승인하지 않았다’, 취소 번복, 다른 스레드의 참인 금액도 검사한다. `python/cottage/core.py`의 grounded와 verify, `python/lounge/agent.py`, `python/lounge/graph/compile.py`의 card 및 실행 직전 검사에서 (주체, 상태, 값, 근거 구절, 현 판본)을 결합한다. 구절을 검증할 수 없으면 원문에서 추출한 표현으로 제한하거나 보류한다. 남은 사실이 없으면 침묵한다. `python -m pytest -q tests/test_claims.py tests/test_dates.py`로 확인한다.
- [ ] **B · 신규성 및 무호출**　`tests/test_revisions.py`와 `tests/test_service.py`에 `test_refresh_before_decision_delivery_effect`, `test_noop_skips_model`을 추가한다. 초기 과거 자료·재수집은 기록만 하고 기존 유효 승인은 유지한다. 동일판 충돌·역순은 최신판으로 덮어쓰지 않는다. 정정·철회·직접 회신은 이전 카드와 실행을 닫는다. `python/cottage/revisions.py`, `crates/cottage-core/src/revision.rs`, `python/lounge/{runner,connections,executor}.py`에서 입력의 현재 판본·상태를 판단 직전, 표시 직전, 효과 직전에 대조한다. 재조회 실패는 보류, 확인 가능한 빈칸만 중립 질문으로 남긴다. 합성 재생은 독립된 원본 공급자의 반환을 시점마다 바꾼다. 감사·인사·공유뿐인 입력은 lookup과 live_model, 카드 모두 0회여야 한다. “감사합니다. 마감은 18일로 정정합니다”는 변경으로 처리한다. `python -m pytest -q tests/test_revisions.py tests/test_service.py`와 `cargo test --workspace --locked`로 확인한다.
- [ ] **C · 집중과 기기**　`tests/test_attention.py`의 `test_deadline_before_focus`에서 충분한 집중 뒤 “30분 뒤 제안서 마감입니다. 검토해 주세요.”를 넣는다. 30분 경계와 1초 초과, 위조 urgent, 취소·잠금·긴급 끄기를 비교한다. `python/lounge/service.py`의 cycle에서 집중 차단 전에 원문 시각과 중요도를 계산한다. `python/lounge/graph/compile.py`에서 card와 cat_state에 같은 키와 urgent를 넣는다. `Apps/Mac/LoungeBridge/BridgeClient.swift`, `Sources/MacLoungeKit/{AttentionPolicy,LoungeBridge}.swift`와 iPhone 표시까지 확인한다. 같은 상태 100회에도 기기 간 능동 알림 합계 1회, 양쪽 상태 일치, 잠금 중 철회된 항목은 복귀 시 0회다. `python -m pytest -q tests/test_attention.py tests/test_bridge.py`, `swift test --filter 'AttentionPolicyTests|LoungeBridgeTests'` 및 D의 UI 검증을 수행한다.
- [ ] **D · 추적과 재현**　`python/lounge/scenes.py`, `python/cottage/history.py`, `tests/test_claims.py`의 기록 검증에 입력 ID, 이전·최신 판본, 개입 가치, 차단 단계·이유, 근거, 선택 경로, 실제 호출 순서, act/ask/hold/silent, 승인·거절·편집·취소·결과를 연결한다. 누락·위조된 호출은 검증 실패, 무호출은 빈 배열이어야 한다. [R01~R09](../../research/2026-12-15-lounge-32-plan.md)와 A~C를 두 원장, Swift 소켓, Mac 카드와 `Tests/iPhoneUI/DashboardTests.swift`에서 대조한다. 무알림도 관측 구간과 전달 건수를 남긴다. `lounge scenes --out "$(mktemp -d)/scenes"`, `python tests/swift_socket.py`와 아래 앱 명령으로 확인한다. `tests/test_live_decision.py`에는 봉인 사례와 다른 합성 입력을 추가한다. 허용된 모델이 없으면 NOT_RUN과 사유를 남기고 다음 단계로 간다.

### P1 · 무엇을 언제, 어느 경로로 전할까

- [ ] **E · 맥락과 중복**　`tests/test_revisions.py::test_context_preserves_changed_obligation`에서 72시간 경계, 21번째 메시지, 창 밖 미결, 추가 정정, 다른 채널의 같은 약속과 제목만 같은 다른 계정·회차를 구분한다. `python/lounge/agent.py`의 read_prior_state와 `python/cottage/revisions.py`를 연결해 소유자·허용된 계정 관계·업무 키·회차·최신 사실과 직전 알림을 비교한다. 동일 근거의 재전달은 0, 다른 업무는 각각 1, 변경은 차이만 1회여야 한다. `python -m pytest -q tests/test_revisions.py tests/test_rooms.py`로 확인한다.
- [ ] **F · 판단 경로**　`tests/test_live_decision.py`의 실제 추론과 별도로 `tests/test_service.py::test_route_limits`에서 모의 호출을 센다. `python/lounge/{agent,role_router,connections}.py`에서 일상 변경은 허용된 경량 경로, 검토·첨부·링크·이미지는 허용된 정밀 경로로 보낸다. 불확실하면 같은 허용 범위에서 한 번만 승격하고 연결 불가·비용 미상·예산 초과 시 보류와 수동 대안을 남긴다. 권한 없는 URL·첨부 조회는 0이다. 입력 바이트·호출 횟수·모델명·선택 사유·확인된 비용과 추정을 구분한다. 읽기 도구와 승인 후 실행을 분리한다. `python -m pytest -q tests/test_service.py tests/test_rooms.py`에서 한도 직전과 초과를 비교한다.
- [ ] **G · 시각과 질문**　`tests/test_attention.py::test_brief_or_direct`에서 개인별 시계, 시간대 전환, 재시작, 집중 종료와 예약 시각 중첩, 정정·회신·잠금 중 철회를 주입한다. `python/lounge/{service,rooms}.py`와 기존 timers에서 최신 미결만 한 번 묶고 빈 묶음은 전송하지 않는다. 사용자가 직접 보낸 질문은 즉시 조회해 답하거나 필요한 권한을 안내한다. 직접 질문으로 실행 승인을 대체할 수 없다. `python -m pytest -q tests/test_attention.py tests/test_room_feed.py`로 검증한다.

### P2 · 정책을 직접 개선할 수 있는가

- [ ] **H · 캔버스와 측정**　`canvas/tests/notifications.spec.ts`와 `tests/test_notifications.py`에서 두 사람의 규칙을 다르게 저장하고 같은 사건 묶음에 전후 차이를 표시한다. `canvas/src.tsx`, `python/lounge/server.py`, `python/lounge/graph/improve.py`와 기존 제안 저장소에 현재 규칙·시간대·시각·빈도·중요 약속 예외를 연결한다. preview는 과거 사례를 읽기만 한다. 승인 전 변화 0, 승인 시 기준 판본 대조, 동시 수정 거부, 복원 후 동일 입력·동일 결과를 검증한다. 거절한 제안은 자동 적용하지 않는다.
- [ ] **H 측정**　같은 기간·같은 라벨 사례로 개입 횟수와 하루당 평균, 피로 표시 수/평가한 알림 수, 기한 전 미통지 수/알려야 했던 업무 수, 불필요 판정 수/판정된 개입 수를 나란히 보인다. 분모 0과 미평가는 미측정으로 둔다. 합성 예상치와 실제 적용 후 관측치를 구분한다. 중요한 약속이 빠지면 변경을 막고, 이후 피드백을 다음 미리보기에 반영한다. `python -m pytest -q tests/test_notifications.py`, `(cd canvas && npm run build && bash check.sh)`에서 저장·재접속·취소·복원을 검증한다.
- [ ] **I · 의견 충돌**　`tests/test_rooms.py::test_conflict_asks_once`에서 Claude·ChatGPT·Muse가 서로 다른 판본을 인용하게 한다. `python/lounge/{rooms,room_feed}.py`와 `python/lounge/graph/goals.py`에서 최신 허용 원문으로 해소되면 질문 0, 불확실하면 방·약속·판본·쟁점당 중립 질문 1회로 제한한다. 재접속·재전달로 늘지 않으며 해소 전 실행 0, 다른 방의 근거 유출 0이어야 한다. `python -m pytest -q tests/test_rooms.py tests/test_room_feed.py`로 확인한다.

## 인수와 재현

[설치 절차](../../../lounge/README.md)에 따라 같은 커밋에서 빌드한다. 새로 제안한 시험 이름은 구현 전이며 현재 실행 가능한 기준선 명령은 [검증 기록](../../../lounge/EVIDENCE.md)에 있다. 저장소 루트에서 별도 시험용 시뮬레이터의 UDID를 SIM으로 설정한 뒤 실행한다.

```sh
swift build --target MacLoungeKit
swift test
xcodegen generate
xcodebuild -project MacLounge.xcodeproj -scheme MacLoungeMac -destination platform=macOS CODE_SIGNING_ALLOWED=NO build
xcodebuild -project MacLounge.xcodeproj -scheme MacLoungePhone -destination "id=${SIM:?}" -parallel-testing-enabled NO CODE_SIGN_IDENTITY=- test
```

앱 빌드, Swift 소켓, 시뮬레이터 UI, 실물 표시와 VoiceOver 시험을 따로 판정한다. 각 SHA에서 명령·종료 코드·수·실패와 재시도·원본 로그·잔여 위험을 기록한다. R01~09와 A~I 각 행에 실제 검증 모드와 결과를 붙이고 미실시는 통과로 합산하지 않는다. 기존 10단계의 장기 평가·실계정·실기기·2027년 1월 Windows 및 Android 계획을 유지한다. 로드맵 수용과 제출·배포는 별도로 판정한다.
