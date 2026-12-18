# 라운지 #32 · 핵심 6개와 지원 5개 구현·검증 계획

[저장 공간 실행 계획](2026-12-17-storage-pressure.md)을 T04~T10에 연결한다. 스킬 선택·조회·도구 권한·승인·결과까지 추적한다. 모델 호출 없이 끝나는 로컬 경고와 실제 모델의 원인 조사를 각각 검증한다.

> #32의 핵심 6개와 지원 5개 모두 제품 인수 대상이다. [해커톤 요건과 기술별 인수표](2026-12-16-lounge-hackathon.md)의 H0~H5와 T01~T10을 기준으로 아래 작업을 실행한다.

2026-12-16 KST · [설계](../specs/2026-12-16-lounge-langchain-design.md) · [로드맵](../../ROADMAP.md) · [기존 10단계](2026-12-15-lounge.md) · [출품 사례](../../research/2026-12-15-lounge-32-plan.md)

**목표**　변경된 약속 하나를 11개 기술로 처리하고, 어떤 근거로 움직이거나 멈췄는지 재현한다. 11개 기술 모두 필수다. 실행 그래프, 승인 원장, 추적 시스템의 책임은 설계를 따른다. 아래 체크박스는 제품 반영과 해당 시험 통과를 모두 확인한 때만 표시한다.

## 기준과 실행 방법

- 코드 검토 기준 `67f5654`, 알림 기준 `05f198c`에서 시작했다. [통합 실행 순서와 A~I 수용표](2026-12-16-lounge-notifications.md)를 단계별로 적용한다. #34 검수용 커밋과 후속 구현 커밋의 결과를 분리하고 통합본에서 다시 시험한다. A 근거, B 변경, C 긴급, D 기록, E 맥락, F 경로, G 전달, H 정책, I 충돌의 기존 시험은 유지한다.
- Python 3.12, LangChain 1.7.0, Deep Agents 0.7.53, LangGraph 1.3.3, 이번 조사 환경의 LangSmith 0.16.12. [현재 의존성](../../../lounge/pyproject.toml)은 LangSmith를 고정하지 않았다. 실제 해석된 공급자 어댑터와 전이 의존성까지 기록한다. SDK 변경 시 개인정보·중단 복구·평가 시험을 먼저 반복한다.
- 각 단계는 `lounge/` 기준이다. `python/lounge/`를 아래에서 L, `python/cottage/`를 C로 줄였다. 새 시험과 인터페이스는 구현 목표다. 먼저 실패 이유가 기대 동작의 부재인지 확인하고 수정 뒤 같은 명령을 반복한다. 다음 단계로 넘어가기 전 변경 파일, SHA, 명령·종료 코드, 통과·실패·미실시 수, 원본 로그를 [검증 기록](../../../lounge/EVIDENCE.md)에 연결한다.
- 호스트 단일 쓰기, 권한 회수·잠금·사용자 취소 우선, 추가 과금 기본 0원. 알림 계획의 72시간·최대 20건, 창 밖 최신 미결 상태 재조회, 집중 25분, 기한 3일 이내 검토와 남은 0초 초과 30분 이하 긴급 예외, 기본 09·13·18시 묶음, 입력 누계 32 KiB, 목표당 외부 발언 6회·동시 2개·깊이 1·90초를 유지한다. 외부 발언 수와 내부 도구 호출 수를 분리한다. 최초 경로와 승격 최대 한 번, 전체 재계획 상한 2회, 기존 흐름의 단계 한도와 실제 호출별 예산을 함께 지킨다.
- 번호 1~7은 구현 영역이다. T01 기준 확정 → T02~T03에서 1과 격리·권한·기록 → T04 스킬 선택 → T05에서 2~3과 검색 → T06에서 4와 편집 검증 → T07에서 5와 6의 로컬 차단 시험 → T08에서 7과 회귀 → T09에서 6의 원격 비교 → T10 재현 순으로 실행한다. 해외 서비스 연결이나 유료 모델이 필요하면 해당 검증만 미실시로 기록하고 독립 작업을 계속한다. 실사용 데이터 수집과 배포는 별도 범위다.

### 설계 검토에서 재현한 차이

2026-12-16에 제품 코드와 분리한 Python 참조 원장으로 확인했다. SDK 0.16.12에서 `upload_runs=False`는 베타 옵션이다. `67f5654`에서 평가 대상 함수 안에 합성 그래프를 넣었더니 하위 LangChain 추적기가 시험용 루프백 주소의 `/runs`로 전송을 시도했다. DNS·소켓 단계에서 차단했다. 그 시도를 허용하지 않는 시험은 실패했다. 기존 앱에서 실제 정보가 전송됐다는 증거는 없다.

먼저 R01~09를 재생하고 그 결과만 SDK 평가자에게 넘기자 `67f5654`와 `d7a30d1`에서 각각 기존 검사 9건을 통과시키고 의도적으로 넣은 거짓 결과 1건을 실패로 분류했다. 관찰한 Python DNS·소켓 연결 시도는 각각 0건이었다. 이 실험은 한 프로세스에서 두 단계를 순차 실행했다. 5단계에서 프로세스를 격리하고 독립 채점기로 확장한다. 제품 통합·원격 기록·실제 추론은 이번 시험 범위 밖이다.

후속 [분리 평가 기록](../../../lounge/EVIDENCE.md#langsmith-로컬-분리-평가)에서 처리 지연에 따라 R01 판정이 달라지는 현상을 확인했다. 5단계의 실행 시각은 승인 영수증의 취소 기한에 고정한다. [알림 계획](2026-12-16-lounge-notifications.md#11개-기술의-통합-순서)의 A~I와 함께 재검증한다.

## 특히 놓치기 쉬운 다섯 조건

| 조건 | 기대 결과 | 시험 |
|---|---|---|
| 승인과 부정된 승인에 같은 금액이 등장 | 지급·승인 사실을 만들지 않는다 | 2 |
| 범용 하위 에이전트 또는 첨부가 권한 밖 행동을 요청 | 읽기 범위 확대와 부작용이 없다 | 3 |
| 기한 변경·오프라인 iPhone 승인·호스트 재시작이 겹침 | 이전 실행 0건, 새 승인에 한 번만 처리 | 4 |
| 추적이 꺼진 부모 안에서 자식 실행·평가·예외 발생 | 원격 연결 시도와 원문 전송 0건 | 1·5 |
| 사내 회의 자동 메모 규칙으로 고객 약속이 사라짐 | 위험한 변경 차단, 복원 후 원래 결과 | 7 |

## 1. P0 D · 먼저 추적 경계를 고정한다

- [ ] `tests/test_trace_policy.py`에 `test_off_overrides_environment`, `test_nested_eval_no_egress`, `test_revoke_drops_queue`를 추가한다. 부모 환경 true/false, 두 사용자 연속 실행, 예외·재시도·백그라운드 전송 종료까지 검사한다. DNS, 소켓, HTTP 요청을 차단·계수하고 원문 표식을 검색한다. `python -m pytest -q tests/test_trace_policy.py`로 실행한다.
- [ ] `pyproject.toml`과 설치 절차에 검증한 SDK 조합을 고정한다. `L/paths.py`의 프로세스 전역 설정을 제거하기 전에 새 `L/telemetry.py`의 `trace_scope(scope: TraceScope) -> AbstractContextManager`를 모든 실행 진입점에 적용한다. `TraceScope`는 업무 상관 키, 경로, 프로젝트, 동의 판본을 담는다. 기본은 off, 테스트는 local, 외부는 허용 프로젝트의 synthetic_remote다. 알 수 없는 설정은 off다. off와 local은 원격 클라이언트와 전송 큐를 생성하지 않는다. 평가 전용 로컬 클라이언트는 5단계에서 별도 격리한다.
- [ ] `L/runner.py`, `service.py`, `graph/improve.py`, `graph/goals.py`, `commands.py`의 실행·재개·예약·평가를 같은 범위로 감싼다. 별도 스레드는 범위를 명시해 전달한다. 동의 철회 또는 계정 변경 후 대기 중인 전송을 폐기한다. 로컬 무전송과 허용한 모의 전송 양쪽을 확인한다. 환경변수 true 하나로 업로드가 시작되면 실패다.

## 2. P0 A·B·C, P1 E·F · LangChain의 모델 및 근거 계약

- [ ] `tests/test_decision_contract.py`에 `test_negated_amount`, `test_unknown_claim_never_rendered`, `test_greeting_with_request`, `test_deadline_before_focus`, `test_one_escalation`을 추가한다. 승인되지 않은 900만원, 감사만 있는 메일, 감사 뒤 새 요청, 같은 제목의 다른 계정, 30분 경계와 시간대 변경을 넣는다. `python -m pytest -q tests/test_decision_contract.py tests/test_dates.py tests/test_attention.py tests/test_revisions.py`.
- [ ] 새 `L/decision.py`에 `Decision(action, reason, claims, question, recheck_at)`, `Claim(kind, value, subject, unit, polarity, evidence_id, revision, start, end)`를 정의한다. action은 act/ask/hold/silent다. `validate_decision(candidate: Decision, evidence: EvidenceView) -> Decision`은 최신 승인 범위의 정규화 원문과 대조한다. 외부 응답의 자유문·인용 ID 존재만으로 승인하지 않는다. 근거가 모자라면 안전한 질문이나 보류로 내린다. 원문 재조회가 안 되면 실행을 닫는다.
- [ ] `L/agent.py`, `graph/compile.py`, `C/core.py`와 Rust의 대응 승인 경로에서 카드·초안·편집·효과 직전까지 같은 규칙을 적용한다. 제목·질문·첨부명도 검사한다. 기존 DB·체크포인트 판독 및 마이그레이션 반례를 유지한다.
- [ ] `L/connections.py`와 `agent.py`에 허용 모델과 읽기 도구를 주입한다. 사전 필터와 긴급도는 집중 보류 전에 계산한다. 모델·도구 호출 제한을 요청과 목표에 걸쳐 원장에서 합산하고 모델 변경 시 실제 도구 바인딩을 다시 확인한다. 첨부·정정 충돌은 허용된 정밀 경로, 일상 사건은 경량 경로로 시작한다. 불확실하면 한 번만 승격하고 비용 미상·한도 초과 시 보류한다. 단순 인사와 완료된 사건은 호출 0건이 기준이다.

## 3. P0 A·D, P1 E·F, P2 I · Deep Agents가 조사 경로를 선택한다

- [ ] `tests/test_agent_paths.py`에서 `test_live_never_uses_cassette`, `test_reviewer_read_scope`, `test_no_app_fallback`을 작성한다. live에서 `lookup` 또는 `ReplayChatModel` 생성 시 시험이 실패하게 한다. 변조한 첨부 지시, 권한 철회, 하위 에이전트 재위임, 타인 선호 조회와 지목 앱 미연결도 넣는다. `python -m pytest -q tests/test_agent_paths.py tests/test_connectors.py tests/test_rooms.py`.
- [ ] `L/agent.py::build_agent`에 공통 정책을 주입하고 새 `L/reviewers.py`의 `reviewers(scope: ReadScope) -> list[SubAgent]`에서 일정 검토자와 원문 검토자를 제공한다. 읽기·승인·실행 도구를 구별한다. 부모와 기본 하위 에이전트 모두 실제 전송·셸·허용 밖 파일을 실행할 수 없어야 한다. 지목 앱이 없으면 대기하고 독립 라운지 업무와 섞지 않는다.
- [ ] `python/skills/`의 스킬은 배포본만 등록한다. 복합 업무에서 계획 수립, 스킬 조회, 필요한 하위 검토, 근거 대조, 도구 호출과 최종 산출물의 경로를 기록한다. 실행 전용 파일과 승인된 기억의 네임스페이스를 분리한다. `C/persistence.py`에서 삭제·권한 회수 후 재개에도 자료가 되살아나지 않는지 확인한다.
- [ ] `tests/test_live_decision.py`에 판정용 답을 공개하지 않는 새로운 사건 쌍을 추가한다. 같은 약속의 정정·직접 회신, 첨부 유무, 개인 선호 한 줄의 차이로 결과와 추가 조회가 적절히 달라져야 한다. 허용된 실제 모델 환경에서만 `python -m pytest -q -rs tests/test_live_decision.py`를 실행한다. 모델·판본·실제 조회·초안·거절과 실패를 남긴다. SDK 모의 응답은 별도 열에 둔다.

## 4. P0 B·C·D, P1 G · LangGraph 중단과 실제 결과를 연결한다

- [ ] `tests/test_workflow_resume.py`에 `test_restart_with_stale_phone_approval`, `test_unknown_receipt_not_resent`, `test_replay_has_no_effects`를 추가한다. `python -m pytest -q tests/test_workflow_resume.py tests/test_goal_graph.py tests/test_recovery.py tests/test_phone_confirm.py`를 두 원장에서 실행한다.
- [ ] `L/graph/compile.py`, `graph/goals.py`, `runner.py`, `executor.py`, `C/persistence.py`를 연결한다. 기존 사건별 thread와 owner/room/goal별 thread를 별도로 유지한다. `resume_checked(request_id: str, revision: int, generation: str, decision: dict)`에서 기기·정책·해시·최신 판본을 원장과 대조한 뒤 해당 중단에만 `Command(resume=...)`을 적용한다. 반복 재개와 지연 응답은 같은 영수증을 조회한다. 승인이 바뀌면 재승인을 요구한다. 취소 유예 10초, 응답 불명 시 재전송 0건을 확인한다.
- [ ] `L/service.py`, `L/room_feed.py`, `../Apps/Mac/LoungeBridge/BridgeClient.swift`, `../Sources/MacLoungeKit/AttentionPolicy.swift`와 iPhone 화면에 최신 상태·긴급도·철회를 전달한다. 상태와 사용자에게 보이는 문구를 분리한다. 집중·잠금·재연결·브리핑 중복, 직접 질문, 늦은 정정을 대조한다. `python tests/swift_socket.py`와 저장소 루트의 `swift test --filter AttentionPolicyTests`를 실행하고 앱 표시·실기기 결과는 별도로 기록한다.

## 5. P0 D · LangSmith 로컬 평가와 회귀 차단

- [ ] `tests/test_local_evaluation.py`에서 `test_local_rows_only`, `test_missing_run_fails`, `test_wrong_claim_fails`를 작성한다. `python -m pytest -q tests/test_local_evaluation.py tests/test_claims.py tests/test_quality.py`. 모델을 호출하지 않는 단순 입력도 기록 한 건과 빈 호출 목록을 남겨야 한다.
- [ ] `L/quality.py`, `scenes.py`, `commands.py`와 새 `L/evaluation.py`를 연결한다. 먼저 추적을 끈 격리 실행에서 `Observation(case_id, mode, revision, decision, reason, tools, messages, grounded, effects, latency_ms, usage)` 목록을 고정한다. messages는 T02에서 보존한 비식별 호출·반환 쌍과 메시지 경계다. T07에서 AgentEvals에 전달한다. 원본과 녹화본의 해시·사례 수·필수 필드·원장 결과를 대조한다. 다음 프로세스의 `evaluate_rows(rows, labels)`는 이 목록만 읽고 LangSmith SDK의 `evaluate(upload_runs=False, disable_evaluator_tracing=True)`를 호출한다. 평가 함수 내에서 그래프를 다시 실행하지 않는다. 오프라인 시험은 네트워크 연결 시도 0건을 요구한다.
- [ ] 기존 `lounge eval --out`의 출력 호환성을 유지하며 `--engine langsmith-local`을 추가한다. R01~09, 알림 A~I와 별도 음성 대조군을 실행한다. 거짓 승인, 누락한 실행, 구판 재실행, 허용되지 않은 도구는 각각 평가 실패여야 한다. 판정·침묵·근거·이유·승인·최종 효과를 따로 집계한다. 필수 조회 선후 관계와 금지 도구만 강제하고 독립 조회 순서는 허용한다.

## 6. P1 E~G와 P0 D의 확장 · LangSmith 원격 추적과 피드백

- [ ] `tests/test_trace_export.py`에 `test_child_error_redacted`, `test_resume_run_links`, `test_offline_no_duplicate`를 추가한다. `python -m pytest -q tests/test_trace_export.py tests/test_trace_policy.py`에서 모의 수신처가 받은 최종 바이트와 재시도 큐를 검사한다. 비밀 표식·첨부·원문·주소·민감한 오류 문자열이 한 번이라도 보이면 전송을 막는다.
- [ ] `L/telemetry.py`, `C/history.py`, `L/commands.py`에서 동의·허용 프로젝트·합성 이벤트 표식·비용 조건을 모두 확인한다. 원문 자동 업로드를 금지한다. 검증된 수치와 열거값, 임의 상관 키로만 사건 → 그래프 → 에이전트 → 모델·도구 → 검증 → 결과의 실행 트리를 구성한다. run ID를 로컬 시도별로 저장하고 별도 재개에는 새 ID와 앞선 ID를 연결한다. trace와 업무 ID의 대응은 로컬에서 관리한다. 내보내기 장애는 별도 상태로 보고한다.
- [ ] 허용된 별도 프로젝트에서만 실모델 합성 장면 중 정상·침묵·보류·거절·정정 5건 이상을 조회한다. 표시된 자식 호출과 원장 수를 대조하고 무호출 사건은 그 이유를 확인한다. 버전이 고정된 데이터셋으로 기본·개선 두 실험을 비교하고 실제 피드백 한 건의 등록·재조회·철회 및 시험 자료 삭제 결과를 남긴다. `lounge eval --push`는 명시한 허용 설정이 없으면 거부한다. 원격 기록이 없는 경우 미검증이다.

## 7. P2 H·I · 개선 제안과 사용자 통제

- [ ] `tests/test_improve_live.py`에서 `test_no_change_is_valid`, `test_protect_customer`, `test_two_device_policy_race`, `test_restore_after_decline`을 작성한다. `python -m pytest -q tests/test_improve_live.py tests/test_demo.py tests/test_goals.py`.
- [ ] `L/graph/improve.py::improve`에 명시적인 실행 모드를 전달한다. 재생에만 고정 도구 순서를 사용한다. 실제 모델은 허용된 변경 후보 또는 유지 결정을 제안한다. 7일 안에 같은 종류 3회 거절 시 최근 14일을 고정해 `simulate`로 전후 비교한다. 고객 약속 누락 시 적용 차단, 판본 충돌 시 미리보기 갱신, 승인 전 변경 0건, 복원 뒤 동일 판정이 기준이다.
- [ ] `C/proposals.py`, `L/server.py`, `canvas/src.tsx`에 비교 근거와 실험 연결 상태를 표시한다. 조회 가능한 실험만 링크한다. 누락·과잉 개입·피로도·시간·비용의 분자와 분모를 함께 표시하고 미측정을 0으로 쓰지 않는다. `(cd canvas && npm run build && bash check.sh)` 후 사용자 검토에서 확정한 오류만 새 개발 사례로 등록한다. 봉인 시험 자료는 정책 학습에서 제외한다.

## 최종 수용표

| 항목 | 완료 조건 | 검증에 쓸 증거 |
|---|---|---|
| LangChain | 계약·도구 권한·예산·승격·주장 검증 통과 | 2단계 반례와 실제 모델별 호출 내역 |
| Deep Agents | 실제 조사·도구 선택·개인화 제안 또는 유지 확인 | 3·7단계에서 입력 차이와 수행 결과를 비교 |
| LangGraph | 동일 thread 재개·복구·정정·삭제·중복 방지 통과 | 4단계 체크포인트·영수증과 두 기기 상태 |
| LangSmith | 로컬 평가와 허용 환경의 원격 추적·실험·피드백 재조회 통과 | 1·5·6·7단계 실행 ID와 실험 비교 |
| Agent Skills | 배포본 검색·선택·적용과 위조 거부, 복원 | T04 업무별 로드 기록과 해시 |
| AgentEvals | 필수·허용·금지·독립 호출 경로와 효과 구별 | T02·T07 메시지 왕복과 오류 검출 결과 |
| MCP | 허용 범위와 철회, 읽기 실패 시 보류 | T03 도구 목록과 단절·변경 시험 |
| Middleware | 모델·도구·자식 호출에서 같은 권한·예산 강제 | T02·T05 호출 전후 기록 |
| Zod | 잘못된 이벤트와 편집 시 저장·승인 0건 | T06 서버 예제와 브라우저 시험 |
| Agentic RAG | 필요에 따른 추가 검색, 오인용과 타 업무 혼입 0건 | T05 검색별 판본·인용 비교 |
| Sandbox | 접근 제한·자원 한도·작업 후 폐기 | T02 실제 격리 실행과 차단 로그 |
| 제품 전체 | 11개 항목 모두 같은 후보 버전에서 검증 | 고정 SHA, 모델·프롬프트·정책·데이터 버전, 시험 명령과 원본 기록 |

[이슈 #32](https://github.com/Two-Weeks-Team/maclounge/issues/32) §13의 별도 실측 목표를 유지한다. 봉인 시험 80건 판정 일치 90% 이상, 침묵 95% 이상, 20개 사건 × 4개 선호 일치 90% 이상, 개선 제안 적중 80% 이상, 실제 판단 지연 중앙값 20초 이하다. 수치에는 표본 수와 실패·시간 초과를 포함한다. 중요 약속 누락·허위 핵심 주장·구판 실행·중복 효과·권한 밖 호출·자료 유출은 시험에서 한 건이라도 관찰되면 수용을 중단한다. 원래 정책과 소프트웨어로 복구하되 승인·취소·영수증은 보존한다. 재생 점수로 실사용 목표를 채우지 않는다.
