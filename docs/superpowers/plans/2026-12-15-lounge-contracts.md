# 라운지 v2 · 원장, 자율 실행, 방과 기기의 구현 계약

> 2026-12-16 개발 착수 이후 #32의 알림 세부 기준은 [알림 판단 구현·수용 기준](2026-12-16-lounge-notifications.md)에서 관리한다. 아래 평가와 승인 상태는 작성 시점의 이력이다. 기술 범위와 작업 순서는 [해커톤 요건과 기술별 인수표](2026-12-16-lounge-hackathon.md)의 H0~H5와 T01~T10을 따른다.

[구현 계획](2026-12-15-lounge.md) · [준비와 첫 시험](2026-12-15-lounge-baseline.md) · [연동·출시 시험](2026-12-15-lounge-delivery.md)

[첫 세 앱과 전원 관리](../specs/2026-12-15-lounge-team.md)의 역할과 출시 범위를 우선한다. 아래는 `94add90`에서 앞으로 구현할 규격이다. 충돌하면 [설계 §9](../specs/2026-12-15-lounge-design.md)의 단일 호스트·정정 시점·실제 왕복·폰 연결·삭제 조건을 우선한다. 본문의 `owner`는 하나의 사용자 공간을 뜻한다. 화면에 보이는 이름은 식별자나 인증 근거가 될 수 없다.

## 1. 데이터 이관과 구현 경계

| 책임 | 변경 위치와 함수 | 결과 |
|---|---|---|
| DB 시작 | `python/cottage/core.py:Core.__init__`, `crates/cottage-core/src/lib.rs:Core::open`, 신규 `python/cottage/migrations/002.sql` | 동일 SQL을 Python 패키지에 포함하고 Rust도 같은 파일을 내장한다. 버전 검사 전에 쓰기 금지 |
| 정정·기처리 | `python/cottage/revisions.py:classify(previous, incoming)`, `crates/cottage-core/src/ledger.rs:ingest` | 내부 판정 5종, 외부 `Core.ingest`의 기존 2항 튜플 보존 |
| 승인·실행 | `python/cottage/effects.py`, 양쪽 `decide/cancel/claim_executable`, `python/lounge/executor.py` | 원장만 승인·선점한다. 파일 생성은 호스트 하나에서 수행한다 |
| 대기열 | `crates/cottaged/src/main.rs`, `python/lounge/{daemon,service,controls}.py` | 호스트 수신 순번·시각, 취소·정정 우선, 반복 시 같은 결과 |
| 요청 재개 | `runner.py:drive/resume`와 `graph/goals.py` | 현재 판본과 대기 요청만 재개, 실행 결과와 판단 기록 분리 |
| 표현 계약 | `lounge/schemas/`, `lounge/fixtures/golden/`, `tests/test_contract.py`, Swift·Rust 대응 시험 | 필드·상태 추가와 동시에 정상 예시, 구 버전, 거부 사례를 같은 변경 단위에 포함 |

**이관 순서** · 현재 Python과 Rust는 DB를 열 때마다 같은 `schema.sql`을 실행하고 마지막 줄이 `user_version=1`로 설정한다. 이 줄을 제거한다. 신규 전용 초기화와 버전별 이전을 분리하고, 서버·CLI·daemon이 동시 실행되어도 이전은 호스트 시작 단계에서 한 번만 수행한다.

1. 신규 경로 `<home>/v2/lounge.db`를 사용한다. 기존 v1 실행기를 중단하고 활성 프로세스와 미처리 작업을 확인한다. 기존 호스트가 계속 쓰거나 전환 완료를 확인할 수 없으면 파일 실행을 막는다. 구 바이너리는 더 높은 버전을 스스로 거부하지 않으므로 새 파일을 옛 경로에 두지 않는다.
2. `runner.lock`과 이전 잠금을 획득한다. 원본을 SQLite 백업 API로 일관되게 복사한다. WAL이 열린 DB 파일만 복사하지 않는다. 사본의 무결성·외래 키·행 수·복구 가능한 백업 경로를 기록한다. 빈 DB는 새로 만들고 미래 버전과 출처 불명 버전 0은 쓰기 전에 중단한다.
3. **사본에서** `BEGIN IMMEDIATE`로 이관한다. 변경 SQL과 미이관 상태 보류, `PRAGMA user_version=2`를 한 트랜잭션에 넣는다. Python의 `executescript`가 외부 트랜잭션을 끊는 경로를 피하도록 명시적 시작과 커밋을 같은 스크립트로 묶는다. 실패 시 롤백 후 사본을 격리한다.
4. v1의 승인 대기·취소 대기는 `needs_review`로 옮기고 기존 예약 실행을 해제한다. 실행 중이던 건은 결과 조회 전 `unknown`이다. 처리 완료·취소·거절은 이력으로 유지한다. 기존 타이머, 대기열의 승인, 체크포인트와 휴대폰의 재전송도 실행 권한으로 승계하지 않는다.
5. 두 백엔드로 두 번씩 다시 열어 버전 2, 동일 행 수, 무효화된 옛 실행 0건, `integrity_check=ok`와 외래 키 오류 0을 확인한다. 호스트 세대와 활성 경로를 원자적으로 교체한다. 실패하면 활성화 전에는 기존 경로로 복원한다. 활성화 후에는 신규 실행을 중지하고 새 효과·취소·삭제를 대조한다. 오래된 백업을 즉시 실행 호스트로 올리지 않는다.

**시험** · `tests/test_migration.py`에서 빈 DB, v1에 승인·취소·실행 중·완료가 각 1건인 DB, v2, 미래 버전, 다른 프로세스가 연 DB로 매 단계 강제 종료를 주입한다. `cargo test --workspace --locked`와 `python -m pytest -q tests/test_migration.py`에서 중복 이관과 옛 실행 모두 0이어야 한다. `tests/test_migration.py::test_commitment_links_v2`에서 002.sql로 관계 표를 생성한다. 근거 없는 v1 자료에서 연결 추정 0, 동일 메일의 다른 약속 2건 유지, 동일 연결 중복·다른 소유자 근거·미허용 근거 유형 거부, 재개방 후 행 수 보존과 외래 키 오류 0을 확인한다. wheel을 빈 폴더에 설치해 SQL 포함 여부도 확인한다.

### 추가 저장 구조

기존 `events·approval_requests·receipts`와의 관계를 유지한다. 다음은 핵심 열과 제약이다. 시간은 UTC 밀리초, 논리 순서는 호스트가 부여한 증가 정수, 외부 ID는 계정 안에서만 유일하다. 사용자별 파일은 분리한다.

| 신규 저장 단위 | 키와 필수 제약 |
|---|---|
| `object_heads`, `revisions` | `(owner,object_key)`당 현재 판본 1개. 이력 PK `(owner,object_key,revision)`, `event_id`로 사건 연결. 원본 버전·의미 해시·반영 순번·상태 보관 |
| `commitment_links` | PK `(owner,source_account,message_id,object_key)`. 계정 키는 제공자까지 포함한다. 같은 소유자의 약속과 근거를 참조하고 `thread_id,evidence_id,link_basis`를 둔다. 근거 유형은 `calendar_uid,reply_ref,user` 중 하나다. 스레드와 메시지의 역조회 색인을 둔다. |
| `request_bindings` | `request_id` PK, `object_key,revision,host_epoch,policy_version,scope_hash,digest_v2,expires_at,status`. 옛 승인과 교환 금지 |
| `effects`, `effect_log` | `effect_id` PK, 요청당 1개, `work_key,revision,state,expected_hash,output_ref`. 논리 작업별 진행·미확인 효과는 최대 1개. 완료된 동일 의도의 재생도 차단 |
| `ingress` | `seq INTEGER PRIMARY KEY AUTOINCREMENT`, `(sender_id,message_id)` 유일. 수신 시각·종류·본문 해시·처리 결과. 기존 inbox의 비운 본문을 처리 결과로 해석하지 않는다 |
| `goals`, `steps` | `goal_id`, `(goal_id,revision,step_id)`. 성공 조건·의존성·마감·잔여 예산·대기 요청·마지막 체크포인트 및 결과 참조 |
| `rooms,members,identities,grants` | `room_id`, `(room_id,identity_id)`. 계정 주체와 권한 세대, 동의 대상·필드·목적·기간·철회 순번. 비밀은 OS 키 저장소의 참조만 |
| `messages,read_cursors,tombstones` | `(room_id,seq)` PK, `(room_id,author_id,client_message_id)` 유일. 기기별 수신 순번과 사용자 읽음 분리. 삭제 순번은 본문 삭제 후에도 보존 |
| `assignments,results,budget_entries` | `assignment_id`, `(assignment_id,result_id)`, `(goal_id,call_id)` 유일. 과제의 판본·자료 해시·권한 세대·예산 예약과 실제 사용을 연결 |

## 2. 사건과 약속을 구분하는 규칙

`object_key`는 소유자·출처·출처 계정·원본 ID·발생 회차로 만든다. 반복 일정은 원래 회차 식별자를 유지해 시간이 옮겨져도 같은 약속으로 본다. 회의 전 안내와 종료 후 회신은 서로 다른 처리 목적이다. 메일은 스레드와 명시적으로 연결된 약속을 사용한다. 연결 근거가 없는 동일 제목끼리 합치지 않는다. 원문 ID가 없는 자료는 허용된 정규 URL 또는 공유 항목의 로컬 ID를 사용한다. 대상을 특정할 수 없으면 질문한다.

1. `sources.py`와 각 커넥터가 `source_account, external_id, occurrence, source_version, fetched_at`을 공급한다. 버전 비교는 공급자가 보장하는 순서에만 의존한다. 불투명한 버전 문자열을 사전순으로 정렬하지 않는다. 수신자 집합, 기한·시간대, 산출물, 회신 상태, 관련 원문을 정규화한다. 앱이 실제 확인한 발신자·스레드·회신 대상 또는 명시적 사용자 확인이 있어야 기처리로 닫는다.
2. `classify`는 최초 입력을 `revised`의 초기 판본으로 처리한다. 동일 사실 재전송은 `unchanged`, 과거 버전은 `older`다. 두 경우 현재 요청 유지와 새 실행 0을 요구한다. 형식만 달라진 경우에는 최신 확인 시각과 원본 버전만 갱신한다. 사실 변경은 `revised`, 확인된 완료는 `resolved`, 선후 불명·동일 버전의 상충 자료는 `ambiguous`다. 후자의 세 경우는 옛 실행을 먼저 막는다.
3. `unchanged/older`는 기존 튜플 `("Duplicate", original)`로 반환하고 이유는 기록한다. 그 외에는 새 사건 ID로 `("New", event)`를 반환한다. `dedupe_key`는 객체·단계·호스트 판본을 요약한다. `resolved/ambiguous`는 모델 실행 전에 각각 종료·보류로 분기한다. 원문이 A→B→A로 바뀌어도 세 번째는 새 판본이다.
4. §1의 이력 추가와 현재 행 조건부 갱신, 요청·대기 효과 중지, 카드 갱신을 원자적으로 처리한다. `graph/nodes.py`의 `seen` 키도 판본 단위로 조정한다. `agent.py:read_prior_state`는 권한 내 동일 객체의 이전 판본 최대 10건을 최신순으로 반환하고, 현재와 다른 사실·이전 판단·확인된 결과를 인용한다. 현재 판본 자체와 다른 방의 대화를 제외한다.
5. `test_revisions.py`에서 동일 입력, 공백 변경, A→B→A, 구판 역전, 같은 제목 타 회차, 반복되는 현지 시각, 수신자 제거, 다른 계정, 회신 흉내를 낸 본문, 조회 실패를 비교한다. 각 경우 승인 유효 수·실행 파일·근거·사용자 카드 수를 검증한다.

**새 메시지와 기존 약속의 연결** · [정정 연결 규칙과 두 구현의 인수 사례](2026-12-16-lounge-preflight.md)를 적용한다. 원문별 ID와 약속의 object_key는 별도로 유지한다.

## 3. 승인과 취소가 경합할 때

**서명 대상과 멱등성** · 승인 해시는 변경 검출에 사용한다. 승인 주체는 페어링된 세션과 권한으로 별도 확인한다. 양쪽 백엔드가 UTF-8, NFC, 키 정렬, 공백 없는 JSON, 정수 및 UTC 문자열로 같은 바이트를 생성해야 한다. 부동소수점·중복 키와 정규화 충돌은 거부한다. 원본 파일 해시는 바이트 그대로 계산한다.

- `digest_v2 = SHA256(canonical({schema,owner,room_id,request_id,object_key,revision,proposal_id,action,execution_mode,provider,account_id,recipients,attachment_hashes,cost_limit,tool,args,evidence_versions,scope_hash,policy_version,host_epoch,expires_at,preview_hash}))`. 입력에는 모든 키를 포함한다. 해당하지 않는 단일 값은 null, 목록은 빈 배열, 비용 한도는 통화와 최소 화폐 단위 정수로 표현한다. 승인 편집은 신규 요청이다. 근거와 수신자를 다시 검사한다.
- `work_key`는 설계 §9의 업무 키다. 방 ID를 넣지 않는다. `effect_id`는 승인된 의도당 새 UUID다. 기존 `idempotency_key`는 이 ID를 SHA-256으로 변환해 64자리 제약을 유지한다. 다른 방에서 같은 업무를 다시 요청하면 진행·미확인 상태는 보류하고 같은 판본의 완료 결과는 권한 범위에서만 재사용한다.
- `receipts.json`과 양쪽 구현에 `blocked, unknown`을 추가한다. `pending_undo → executing → done` 사이에 `cancelled, blocked, unknown, failed`를 구분한다. 확실한 미실행만 `failed`다. 미확인 효과가 있으면 새 승인도 중지한다.

**실행 순서** · `service.cycle`은 현재 100건까지 읽고 그래프 재개 뒤 `tick`을 부른다. 이 사이에 들어오는 제어를 놓치지 않도록 아래 경계를 만든다.

1. Python과 Rust daemon이 검증한 입력에 호스트 `received_at, seq`를 할당한 후 저장이 끝나야 ACK한다. 같은 ID와 같은 바이트는 이전 결과를 돌려주며 같은 ID의 다른 내용은 거부한다. ACK는 수신 확인이다. 앱에서 ‘취소됨’은 원장 결과로만 표시한다.
2. `authorize`는 가장 최근 판본·권한·근거의 `fresh_until`·만료를 검증하고, 승인 시 10초 이상의 대기 영수증을 만든다. 최초 승인 뒤에는 같은 요청의 중복 응답을 성공 결과로 재사용한다. `correct`는 선호 제안과 현재 판정에 대한 취소를 분리한다. 현재 판정 철회는 실행 중지까지 한 트랜잭션에 반영한다.
3. 기한 안에 호스트가 저장한 취소는 처리 시각과 관계없이 유효하다. 경계 시각과 이후에도 공개 전 확정된 중지·정정은 우선한다. 기기 자체 시각은 표시용이다. 취소가 승인보다 먼저 오면 요청에 취소 표시를 남겨 뒤늦은 승인을 막는다. 재부팅 또는 시계 역행으로 시간을 확신할 수 없으면 보류한다.
4. 원문 재조회와 폰 확인은 DB 쓰기 잠금 밖에서 한다. 게시 직전 `BEGIN IMMEDIATE` 안에서 입력 순번 경계를 다시 읽고 관련 취소·정정·권한 변경을 반영한다. 미분류 입력이 남거나 판본·권한·세대·만료가 다르면 공개를 연기한다. 모델 호출, 네트워크 대기, 재귀적 그래프 실행을 이 잠금 안에 넣지 않는다. 101번째 취소와 9.7초 수신·12초 처리도 결과 0이어야 한다.
5. `claim_effect`는 하나의 의도만 선점한다. 파일 바이트를 생성하고 예상 해시·최종 상대경로를 먼저 영속화한다. 전용 폴더에 비공개 임시 파일로 쓰고 동기화한 후 4번의 최종 검사와 덮어쓰기 없는 원자적 공개를 같은 쓰기 잠금에서 처리한다. macOS에서는 같은 볼륨의 하드 링크 생성으로 기존 경로 충돌을 감지한다. 지원하지 않는 파일시스템은 보류한다. 디렉터리를 동기화하고 파일을 다시 열어 해시·수신자·본문 또는 일정 정보를 대조한다.
6. 공개 직후 종료되면 `service.run`이 재시작 시 `recover(lookup)`에 실제 결과 조회기를 전달한다. 일치한 파일은 완료, 불일치·조회 실패·효과 불명은 `unknown`으로 둔다. 검증된 미공개 임시 파일만 정리한다. 이미 공개한 파일은 숨기거나 덮어쓰지 않는다. 결과가 수정 필요하면 이유를 기록한다. 기존 모의 SMTP의 확정 미전달과 실제 조회 불가를 별도 사례로 둔다.

**검토 근거** · 독립 검토가 지적한 버전 초기화, 대기열 도착과 처리 시각의 차이, 옛 폰 답 재생을 `94add90` 양쪽 구현과 대조했다. §2의 날짜 누락은 재현했다. 이관·경합·옛 폰의 추가 반례는 구현 시 시험한다.

### 외부 행동의 승인 범위

제안은 `proposal_id,goal_id,revision,reason,next_action,expires_at`으로 식별한다. `prepare_draft`, `save_file`, `send_email`, `create_event`, `keep_awake`는 각기 다른 결정이다. 권한이 없는 새 업무는 준비 제안에서 기다린다. 거절·기처리·기한 만료는 해당 판본의 제안을 닫는다. 외부 실행 전에는 실제 수신자·계정·변경 내용·첨부 해시·비용을 프리뷰와 승인 해시에 함께 묶는다. 로그는 역할별 검토와 소유자의 결정을 구별한다.

실제 커넥터에서는 발송·등록 직전까지 취소와 정정을 반영하고, 원장에 실행 의도와 요청 키를 확정한 뒤 잠금 밖에서 호출한다. 응답이 끊기면 공급자 ID나 요청 키로 조회한다. 확인 실패는 `unknown`이다. 파일 준비가 같은 이름의 외부 도구로 잘못 승격되지 않도록 `execution_mode=mock|local_file|provider`와 공급자·계정도 승인 해시에 포함한다. 모의·로컬 승인은 실제 경로에서 거부한다. 초기에는 임의 재시도하지 않는다.

## 4. 목표를 끝까지 처리하는 LangGraph

**상태 경계** · `GoalState`에는 `owner,room_id,goal_id,revision,step_ids,active_step,waiting_request_id,attempts,budget_ref,policy_version,source_refs,result_refs,status`만 둔다. 원문·토큰은 저장하지 않는다. 대화 스레드의 인증과 독립적으로 실행할 때마다 원장의 접근 범위를 검사한다. 기본 체크포인트가 도구 메시지와 원문을 저장할 수 있으므로 민감한 응답은 저장 전에 참조로 바꾸고 조회 시 최신 권한으로 다시 읽는다.

| 노드 | 입력과 출력 | 다음 단계 |
|---|---|---|
| `plan` | 사용자의 목표, 승인한 제한, 완료 조건 → `[{step_id,depends_on,tool,required,check}]` | 존재하지 않는 의존성·순환·허용 밖 도구는 거부한다. 정보 부족이면 질문 하나 |
| `read` | 현재 판본, 유효한 출처 → 원문 식별자, 위치, 조회 시각과 신뢰 범위 | 필수 조회 실패 시 두 번까지 재시도 후 보류한다. 선택 자료의 누락은 보고에 표시 |
| `propose` | `create_deep_agent` 도구 호출, 근거 → 구조화한 판단과 초안 | 필수 사실마다 근거와 일치해야 한다. `silent`는 사유와 함께 종료, `hold/ask`는 재개 조건 기록 |
| `wait` | 승인 요청, 외부 회신 또는 사용자 질문 → `interrupt` | 요청 ID·판본·권한을 다시 확인한 이벤트만 재개한다. 기한 초과는 대기 또는 차단 |
| `verify` | 원장 영수증·조회한 파일·검증된 응답 → 성공 조건별 참·거짓·미확인 | 필수 조건이 거짓이면 남은 단계만 재계획한다. 미확인 쓰기는 재시도하지 않는다 |
| `finish` | 확인한 필수 결과와 비용 → 완료 보고·출처·미해결 사항 | 완료한 목적은 재실행하지 않는다. 기처리·중단·확인 대기는 서로 다른 상태로 보여 준다 |

- `thread_id=owner/room/goal`은 호스트가 생성한 불투명 ID만 연결한다. 이벤트 자식 흐름의 `event_id:flow`와 부모의 대기를 `(goal_id,revision,step_id,child_thread,interrupt_id,request_id)`로 묶는다. 한 단계의 승인 주체는 하나다. 기존 Deep Agents 승인 중단이 요청을 만든 경우 부모는 그 결과를 구독한다. 부모가 중복 요청을 만들지 않는다.
- 중단된 그래프는 원장 반영 후 한 번만 재개한다. 결정이 저장되고 재개 전에 종료되면 미소비 결정과 체크포인트를 대조한다. 재개 직후 종료돼도 같은 단계가 만든 초안·과제·효과를 다시 만들지 않도록 `(goal_id,revision,step_id,operation_id)`에 유일성을 둔다. 새 판본은 옛 타이머와 대기 중인 호출을 닫는다.
- 동시 두 목표는 공정하게 한 단계씩 처리한다. `processed=-1`은 원인별 재시도 가능·사용자 입력 필요·영구 오류로 나누고, 일시 조회만 최초 실패 뒤 1초·4초 후 재시도한다. 예약 시각이 지나면 최신 판본에 한해 한 번만 처리한다. 제한은 재시작 후에도 유지한다.
- 도구·메모리·스킬은 배포한 허용 목록으로 고정한다. 출처가 지시하는 도구 실행, 첨부에서 제안한 참여자 추가, 다른 방 검색은 거부한다. 모델의 원판정과 규칙이 바꾼 최종 판정, 이유 코드, 차단한 도구 호출의 이름·해시만 기록한다. 모델 내부 사고 과정은 요구하지 않는다.

## 5. 단톡방과 공급자 어댑터

**입력 계약** · `route`는 현재 인증한 소유자가 입력창에서 선택한 멘션 ID만 해석한다. 권한 필터는 원문·요약·검색·인용·첨부 모두에 적용한다. 예시의 짧은 ID는 설명용이다. 실제 호스트는 UUID로 발급한다.

```json
{
  "schema": 2, "assignment_id": "A1", "goal_id": "G1", "revision": 2,
  "recipient_id": "P1", "grant_id": "K1", "grant_epoch": 3,
  "purpose": "check_public_date",
  "fields": {"public_dates": ["2026-12-18"]},
  "expires_at": "2026-12-15T06:00:00.000Z"
}
```

1. §6의 `assignments.py`로 원장에 저장할 때 수신자별 최소 자료의 해시, 계정 별칭, 방과 정책 버전, 위임 깊이, 과제 비용 상한을 별도 연결한다. 실제 전달 시 수신자가 볼 필요 없는 내부 필드는 제외한다. 승인이 필요한 범위를 먼저 보여 준다.
2. `probe(identity) → capabilities`는 `read,wake,reply,cancel,query_result` 각각을 `verified/unsupported/unknown`으로 반환한다. 계정 변경·동의 철회·인증 만료에 즉시 무효화한다. 원격 권한이 없는 제품은 수동 경로로 유지한다.
3. `dispatch(assignment) → {call_id,status,remote_ref?}`는 송신 전 같은 트랜잭션에서 위임 깊이 1, 외부 발언 6회, 동시 2개, 회차 도구 12회와 과금 한도를 예약한다. 자동 추가 과금은 0원이다. 사용량이 불명이면 예약을 임의로 해제하지 않는다. 원격 발언에 포함된 재멘션은 텍스트다. 무응답 90초는 대기로 전환한다.
4. `post_result`는 인증 주체와 과제의 수신자를 서버에서 대조한다. `assignment_id,result_id,revision,grant_epoch,source_refs,answer`를 검증하고 현재 방·계정·권한·내용 길이와 파일 형식을 검사한다. 잘못된 주체는 읽기 전 거부한다. 철회한 자료는 새로 보관하지 않는다. 유효 권한에서 판본만 지난 응답은 현재 판단에서 제외한다. 같은 결과 ID의 내용 변경은 충돌이다.
5. `status/cancel`은 공급자가 확인한 결과와 로컬 요청을 구분한다. `429`는 허용된 대기 후 상태 조회만 한다. 응답이 유실된 송신은 임의 재전송하지 않는다. 필수 참가자 실패 시 최종 확인을 보류하고 선택 참가자 실패 시 누락을 명시한다. 사용자가 필수 조건을 바꾸면 목표 판본을 올린다.

## 6. 두 기기의 통신과 결정

`Wire`의 바깥 버전은 1로 유지한다. 기존 `MacPoll` 및 `PhoneStatus`에 선택 필드 `roomCapabilities`와 `roomFrame`을 추가한다. 기존 `lounge`는 고양이 거실 데이터이므로 작업방 채팅과 섞지 않는다. 인증된 양방향 메시지에서 양쪽 모두 `rooms/2`를 확인한 세션에만 새 기능을 켠다. 로컬 소켓도 `hello/hello_ack` 양방향 기능 확인과 신규 메시지 종류 검증을 추가한다. 버전 협상 실패 때는 방 결정 기능을 비활성화한다.

- `roomFrame = {v,session_id,epoch,room_id,message_id,kind,seq?,ack_seq?,revision?,body}`. 호스트가 방마다 순번을 발급하며 앱은 명령 ID로 재전송한다. 종류는 `sync,delta,snapshot,ack,decision,stop,challenge,confirm,attachment,error`다. 세션과 주체는 기존 인증 채널에서 검증한다. 손상·미지원 프레임은 승인하지 않고 재동기화한다.
- 전체 암호화와 인코딩 **후** `Wire.maximumBodyLength=16384`를 확인한다. 조각은 원본 최대 4 KiB부터 시도하고 남은 크기에 따라 줄인다. 첨부는 ID·인덱스·전체 크기·총 조각 수·SHA-256을 검증한 후 표시한다. 초기 상한은 첨부 하나 5 MB다. 한도 초과나 전송 실패는 원인을 표시하고 호스트에서 검토할 수 있게 한다.
- 수신자는 연속 저장한 마지막 순번만 ACK한다. 순번 공백은 재요청한다. 보관 범위를 벗어나면 삭제 목록→현재 권한→새 스냅숏→이후 변경 순으로 적용한다. 중간 실패 시 이전 커서를 전진시키지 않는다. 로그아웃·기기 해제 때 로컬 키와 사본을 제거하고 재페어링 전 수신을 거부한다.
- v2 결정은 기존 `LoungeCard`나 `loungeReply`로 싣지 않는다. 옛 앱에는 조작 없는 안내만 보낸다. 완전한 대상·본문·자료 범위가 렌더링된 뒤에만 `decision_id,request_id,digest_v2,preview_hash,session_id,nonce`가 있는 답을 보낸다. Mac이 텍스트로 붙인 `device=iphone`은 인증이 아니다. 같은 결정은 디스크에서 한 번만 반영한다.
- 폰 승인과 실행 확인은 일반 글의 오프라인 전송함에 넣지 않는다. 기존 spool의 세션 없는 새 결정은 거부한다. 최초 승인의 짧은 수신 유효기간은 5초로 정하고, 사람의 검토 시간은 이 시간에 포함하지 않는다. 취소 대기 10초 이상이 지난 뒤 별도 일회용 확인을 보낸다. **같은 세션·활성 화면·일치한 판본**으로 5초 내 자동 회신이 없으면 보류한다. 취소·잠금·단절·재시작은 확인을 폐기한다. 연결 복구 시 재승인을 요구한다.
- 취소는 우선 전송하며 원장 응답 전에는 ‘중지 요청 중’이다. 호스트가 이미 파일을 공개했다면 파일·시각·추가 조치가 필요한 이유를 표시한다. 호스트가 볼 수 없는 정정까지 중단을 보장하지 않는다.

**필수 반례** · 구형 폰의 제목만 있는 카드, 1,701바이트 카드, 암호화 후 16,385바이트, 일부 누락된 첨부, 순번 4→6→5, 같은 답 재전송, daemon 15초 정지, 승인 후 폰 잠금, 원장 선점 직후 권한 철회, 새 호스트에서 옛 세대 답을 시험한다. 허용된 동일 결정의 중복 반영 0, 잘못된 실행 0, 누락된 자료의 승인 가능 상태 0이 통과 조건이다.
