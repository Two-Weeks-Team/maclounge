# #32 검증 기록

## 등록과 제출 조건

2026년 12월 16일 KST. [이슈 등록 기록](https://github.com/Two-Weeks-Team/maclounge/issues/32#issuecomment-7729466162)의 AIFactory와 Luma 등록 계정이 직접 확인받은 계정과 일치했다. 제공받은 대회 팀 화면에서 **ComBba, 리더 ComBba, 팀원 1명**을 확인했다. 원본과 계정 정보는 제출용 소스에서 제외한다. 표지 생성기에 등록명을 반영했다. 기존 PDF와 영상은 이전 버전이다.

[접수 및 심사](https://aifactory.space/ko/competitions/9326), [규칙](https://aifactory.space/ko/competitions/9326/rules), [공지](https://aifactory.space/ko/competitions/9326/posts), [제출 문의](https://aifactory.space/ko/competitions/9326/posts/qna/3319)를 다시 확인했다. 공개 최소 요건 6개, 심사 5개와 제출물 5종은 [계획표](../docs/superpowers/plans/2026-12-16-lounge-hackathon.md#공개-규칙-점검)와 일치한다. 마감은 12월 21일 20시 KST다. 팀 탭의 ‘제출 규칙 없음’과 별도로 전체 단일 ZIP 여부에 대한 문의는 미답변이다. 조회 가능한 브라우저에는 로그인 화면이 표시됐다. 등록 계정의 제출 화면에서 파일별 용량·확장자·추가 약관을 읽기 전까지 포장 형식은 미확정이다. 제출은 하지 않았다.

로컬 비공개 근거는 `ml32-supervise-20261216/tyri/t03-72/`의 `account-match.log`, `team.sha256`, `registration-private.log`, `public-check.md`에 보관한다. 아래 H0 기준표는 당시 검수 기록이다. 등록 이름과 인원은 이 절을 따른다. 이전 선정 여부와 외부 자료별 권리 확인은 남아 있다.

## 실기기와 로컬 모델 선행 시험

2026년 12월 16일 KST · 앱 소스 `443cfca1b8fabd35a78d77bc0d1924d3400ed99c`. macOS 27.2, Xcode 27.2, iPhone 13 실물 iOS 27.2.1 유선 연결. **실물 UI 4개 중 재시험 포함 3개 통과, 단톡방 1개 실패.** 접속 상대는 iPhone 안에서 실행한 모의 Mac이다.

| 대상 | 관측과 판정 |
|---|---|
| 기존 설치 | Mac 0.1.0 빌드 149, iPhone 0.1.0 빌드 148 확인. 기존 등록 상태를 보호하기 위해 별도 사본에서 iPhone 앱·시험 식별자와 표시명만 바꿨다. 기존 서명으로 `org.maclounge.phone.qa` 시험 빌드 성공. 원래 앱이나 기존 페어링에는 시험을 실행하지 않았다. |
| 첫 실행 | `Phone.xcresult` 종료 65. 합성 승인·취소·거절과 연결 지연·앱 복귀 2건 통과. 큰 글자와 단톡방 2건 실패. 첫 큰 글자 시험은 iOS 로컬 네트워크 권한 안내가 화면을 가렸다. |
| 같은 빌드 재실행 | `Retry.xcresult` 종료 65. 큰 글자 1건 통과. 단톡방은 두 번 모두 Mac Agent 메뉴를 탭해도 메뉴가 남아 방을 찾지 못했다. 실제 케이블 재연결·두 기기 알림 합계와 VoiceOver·스위치·음성 명령은 미검증이다. |
| 진단용 시험 | `RoomDiag.xcresult` 종료 65. 임시 사본에서 메뉴를 연 뒤 단톡방 갱신을 시작하도록 시험 순서만 바꿨다. 방 진입과 전달·붙여넣기·중단 뒤 키보드가 열린 상태에서 거절 안내를 확인하지 못했다. 실제 갱신을 유지한 채 진입부터 구판 전송 차단까지 다시 시험한다. |
| Mac 접근성 | 진단 프로세스가 전용 합성 창에서 AXObserver로 제목 변경을 감지하고 기대값을 확인했다. 종료 0. MacLounge 자체의 권한 철회·잠금과 실제 체류 집계는 별도로 남아 있다. |
| 내장 모델 | Mac의 Foundation Models가 별도 Swift 시험에서 합성 A와 B를 구분해 조회 도구를 두 번 호출했다. 정정 기한 12월 18일과 20일, 자료 ID A7과 B9가 각각 일치했다. 종료 0. 제품의 Deep Agents 도구 선택이나 ChatGPT·Claude·Muse 연동은 이 시험으로 판정하지 않는다. |

로컬 `ml32-supervise-20261216/tyri/t03-72/`의 `steps.txt`, `steps-ui.txt`, `phone.diff`, `ui-summary.log`, `ax.log`, `local-check.log`와 세 결과 묶음 및 파일별 해시를 보관한다. 기기 진단과 원본 영상은 비공개다.

### iPhone 단톡방 재시험

2026년 12월 16일 KST · `3f7df987ff8d0f586ecfe1249897e1e8ec1fbd0d`. **연속 실행에서 방 진입 실패가 재현돼 실기기 판정 보류.** 제품과 시험 파일 4개의 해시와 전체 변경분을 빌드 사본에 대조했다. 원래 1초 간격의 방 갱신을 유지했다. 별도 QA 식별자, 유선 iPhone 13, iOS 27.2.1과 모의 Mac을 사용했다.

| 실행 | 결과 |
|---|---|
| 단톡방 단독 | `Room.xcresult` 1건 통과, 59.579초, 종료 0. 방에 들어가 작업을 전달하고 붙여넣은 뒤 중단했다. 키보드 닫기와 거절 안내, 정정 뒤 이전 판본의 발신 차단을 확인했다. 화면을 보내기 버튼까지 내리면 판본 변경 사유 일부가 화면 위로 밀려 가독성 확인이 남아 있다. |
| 같은 빌드 연속 | `Full.xcresult` 3건 통과, 1건 실패, 종료 65. 큰 글자, 승인·취소·거절과 복귀는 통과했다. 마지막 단톡방 시험에서는 Mac Agent를 눌러도 메뉴가 남았다. 첫 실패는 `Missing room`이다. 뒤따른 전달·붙여넣기·중단 기대값과 게시물 검사도 수행할 수 없었다. |

실제 화면에서 VoiceOver가 문장을 읽었는지와 두 기기 사이의 중복 방지는 따로 확인해야 한다. `ml32-supervise-20261216/tyri/t03-73/`에 `ui.patch`, `phone.diff`, `ui.sha256`, `ui-summary.log`, `Room.sha256`, `Full.sha256`, `steps-ui.txt`와 비공개 로그·녹화가 있다. 결과 묶음 두 개에서 파일 122개의 해시를 확인했다.

같은 커밋의 깨끗한 사본에서 `ci.sh`의 replay는 종료 0이었다. Python 780건 통과, 5건 미실시, 캔버스 2건 통과, 합성 개발 40건과 시험 80건의 정답률은 각각 100%였다. 정해진 응답을 재생했으므로 실모델 정확도와 심사 점수는 산출할 수 없다. Swift 소켓은 두 원장별 ACK 51건, 중복 0건으로 종료 0이었다. Ubuntu ARM64 VM의 비특권 Docker 재생은 네트워크를 끄고 25개 기록, 18개 사건, 모의 영수증 2개를 검증했다. 종료 0, VM 보호 설정 1 유지, 종료 후 정지했다. 원본은 `ml32-supervise-20261216/3f7df987ff8d0f586ecfe1249897e1e8ec1fbd0d/`의 `socket/run.log`, `docker/run.log`, `qa-end.log`에 있다. iOS 18.5 시뮬레이터의 첫 실행은 시험 실행기가 시작되지 않아 진단 자료를 보존하고 전용 시뮬레이터를 종료했다. `apps/run.log` 종료 65, 화면 시험 0건 실행으로 미실시다. 이 단계 전 Release 36건과 Swift 409건 및 Mac·시뮬레이터 빌드가 통과했다. 별도 iOS 26.5 시뮬레이터의 메뉴 관련 시험은 4건 모두 통과했다. `apps/26/run.log` 종료 0과 `apps/26/summary.json`을 확인했다.

### 첫 연결 중 메뉴와 단톡방

2026년 12월 16일 KST · `87d7859724171f09917431b9dcb5cf41baae0fa5`. **iPhone 13 실물에서 단독·연속·연결 전환 시험 통과.** `3f7df98`에서 바뀐 파일은 DashboardView와 DashboardTests 두 개다. 처음 연결될 때 메뉴의 사용 가능 항목이 바뀌어도 열려 있는 버튼과 메뉴를 유지한다. 다음에 열면 행을 새로 만들고, Mac 동작과 초대는 선택 순간에 가능 여부를 다시 검사한다.

같은 iOS 27.2.1 기기와 모의 Mac, 같은 1초 갱신 주기로 시험했다. Git 입력 214개를 비교하고 QA 앱·시험 식별자와 표시명 변경 3개를 확인했다. Xcode 시험 빌드는 종료 0이었다.

| 같은 빌드의 실행 순서 | 실제 결과 |
|---|---|
| 단톡방 단독 | `Room.xcresult` 1/1, 59.682초, 종료 0 |
| 앞서 실패한 순서 그대로 | `Full.xcresult` 4/4, 251.016초, 종료 0. 큰 글자, 승인·취소·거절, 갱신 중단·복귀를 거쳐 단톡방까지 통과했다. 마지막 방 시험 61.322초에 중단 거절 안내와 구판 발신 차단을 확인했다. |
| 첫 연결 전 메뉴 열기 | `Special.xcresult` 1/1, 26.668초, 종료 0. 메뉴를 열어 둔 채 첫 응답부터 3회 이상 갱신한 뒤 Mac Agent를 선택해 방 목록을 확인했다. |

위 6회는 서로 다른 시험 5개에 해당한다. 이전 실패에 대한 판정만 갱신한다. 실제 Mac과 iPhone의 알림 합계, 케이블 분리·재연결, VoiceOver 낭독, 판본 변경 안내의 가독성과 전체 앱 회귀는 별도다. `ml32-supervise-20261216/tyri/t03-75/`에 `steps*.txt`, `compare.log`, `qa-input.sha256`, `phone.diff`, `ui-summary.log`, `checks-75.sha256`과 비공개 원본을 보관한다. 세 결과 묶음의 파일 128개 해시를 대조했다. 원장·소켓·재생은 변경 전후 `lounge`와 `Sources`의 Git 트리가 같아 위 결과를 사용한다.

**전체 앱 판정 보류.** 같은 커밋의 별도 iPhone 16 시뮬레이터에서 iOS 18.5 시험 실행기가 시작됐다. 디스크 공유를 끈 뒤와 다시 실행한 뒤 저장 공간 버튼의 세로 위치가 135.33에서 156.67포인트로 바뀌었다. `testFinishedMoveStaysReachableWithoutItsNamesWhileSharingIsOff`의 1636행과 1660행에서 위치 비교가 실패했다. 이 시험에서 파일명과 디스크명 노출 검사는 통과했다. 이전 `4aa3e35`에서는 같은 시험이 통과했다. 원인은 조사 중이다. 원본은 해당 SHA별 `apps/run.log`와 `tyri/t03-75/storage-error.log`에 있다.

### 저장 공간 버튼과 첫 연결 재검증

2026년 12월 16일 KST · `dfc039a99aed3e16ef7e17320ac6d85d52cae498`. 메뉴 버튼의 너비와 높이를 44포인트로 고정했다. `87d7859`와 비교해 제품 변경은 DashboardView 한 파일이다. 시험은 그대로다. 원장·캔버스 입력과 공용 Swift 소스가 일치했다. 문서까지 포함한 첫 비교는 검증 기록 변경으로 종료 1이었다. 문서 변경을 명시한 뒤 다시 대조했다.

유선 iPhone 13과 모의 Mac에서 동일한 QA 식별자로 214개 입력 대조 후 시험 빌드에 성공했다. 저장 공간 공유가 꺼졌을 때와 앱을 다시 실행한 뒤의 버튼 위치·파일명 비노출은 50.117초에 통과했다. 첫 연결 중 열린 메뉴에서 방에 들어가는 시험도 27.500초에 통과했다. 두 실행 모두 종료 0이다. 처음 위치 비교가 실패한 환경은 iPhone 16 시뮬레이터의 iOS 18.5이므로 그 환경에서 다시 확인할 때까지 전체 판정은 보류한다.

같은 빌드의 연속 시험도 4/4 통과했다. 큰 글자 64.956초, 승인·거절·취소 28.982초, 연결 갱신 중단·복귀 91.987초, 단톡방 59.874초였다. 총 245.798초, 종료 0이다. 로컬 `tyri/t03-76/`의 `steps*.txt`, `compare.log`, `Storage.xcresult`, `Special.xcresult`, `Full.xcresult`, `ui-summary.log`와 `checks-76.sha256`에 보관했다. 결과 묶음의 파일 120개 해시를 확인했다.

### 전체 iPhone 회귀 결과

12월 16일 KST · 별도 Git 사본과 iPhone 16 시뮬레이터. **`44a5124`에서는 두 시뮬레이터 모두 통과했다.** 아래는 보완 전후 실패를 포함한 기록이다.

| 버전 | iOS 18.5 전체 | iOS 26.5 선별 |
|---|---|---|
| `87d7859` | 31/32, 종료 65. 저장 공간 버튼 위치 비교 두 번이 한 시험에서 실패 | 3/4, 종료 65. 단톡방 입력창의 초점이 없어 입력 동작 실패 |
| `dfc039a` | 31/32, 종료 65. 저장 공간 버튼 위치 44.310초 통과. 거실의 고양이를 쓰다듬은 뒤 2초 안에 Purring 상태를 확인하지 못함 | 4/4, 종료 0. 단톡방 입력 포함 |

두 버전 모두 18.5 실패 시점에서 앱 검증 스크립트가 중단돼 마지막 서명 없는 일반 iPhone 빌드 단계는 미실시다. 별도 QA 기기용 시험 빌드 결과는 위에 기록했다. 각 SHA의 `apps/run.log`, `apps/Phone.xcresult`, `apps/26/run.log`, `apps/26/Menu.xcresult`, `summary.json`, `exit`를 대조했다. `tyri/t05-78/`에 로그와 결과 파일을 포함한 3,420개와 3,612개의 해시 대조 기록이 있다.

같은 앱·시험 소스의 `44a5124`에서 iOS 18.5 선별 시험을 3회씩 실행했다. 쓰다듬기 3/3, 단톡방 3/3을 통과했다. 저장 공간 시험 3건은 Xcode가 대상 앱의 백그라운드 실행을 확보하지 못해 시간 초과로 실패했다. 위치 비교까지 이르지 못했다. 전체 종료 65, `tyri/t05-78/retry18/`에 결과를 보관했다. 이전 실패와 재시험을 합산해 전체 통과로 기록하지 않는다.

별도 시뮬레이터에서 부팅과 데이터 이전을 완료한 뒤 저장 공간만 재시험했다. 같은 `44a5124`에서 40.165초, 47.662초, 46.279초로 3/3 통과, 종료 0이다. `tyri/t05-78/storage18/`의 `run.log`, `summary.json`, `Retry.xcresult`에 보관했다.

같은 `44a5124`의 깨끗한 사본에서 Release 36건, Swift 409건, macOS·일반 iOS 시뮬레이터와 일반 iOS 기기 빌드가 통과했다. iPhone 16 시뮬레이터 iOS 18.5 전체 32/32와 26.5 선별 4/4 모두 건너뜀 0, 종료 0이다. 앱 전체와 별도 저장 공간 시험의 로그·결과 파일 각 3,492개와 1,453개를 `tyri/t05-79/44a5124.sha256`과 `storage18.sha256`으로 대조했다. 이후 `c6e95da`의 Swift 변경은 HostRefusals 한 파일이다.

### H2 스킬 손상과 복구

12월 16일 독립 시험에서 설치된 하루 정리 스킬 하나만 손상시켰다. 매번 정상 3종 유지, 손상 항목 제외, 복원 후 4종 회복을 확인했다. 첫 작업 사본의 `skills.py` SHA-256 앞 12자리 `8ae2a426c099`에서 6/8 통과, 참조와 목록 형식까지 확장해 6/10 통과, 두 실행 모두 종료 1이었다. 문자열·목록 형태의 메타데이터와 본문·참조의 문자 인코딩 손상이 전체 목록 처리를 중단시켰다. 수정 사본 `885690bc93e5`에서 같은 10건 통과, 종료 0이다. `tyri/t04-review/`의 `steps*.txt`, `initial/`, `revision1/`, `review1.sha256`에 보관한다. 패키지 설치와 실모델의 선택은 별도 검증 대상이다.

### T04 실제 패키지 설치와 선택

2026년 12월 16일 KST · `209af6f6d30b7bf8f2892c8acb1e616dd95cd543`. **설치·복원과 재생 모델의 선택 통과.** 실제 모델이 설명만 보고 업무에 맞는 스킬을 선택하는지는 T05에서 확인한다.

독립 Git 사본에서 위 수정 사본의 구현과 스킬 폴더가 일치했다. 캔버스 소스가 동일한 `3f7df98`의 검증된 빌드 결과를 함께 넣고 Maturin으로 wheel을 만들었다. 별도 Python 3.12.4 환경에 pip로 설치했다. Deep Agents 0.7.53, LangChain 1.7.0, LangGraph 1.3.3, LangSmith 0.17.0에서 의존성 검사가 통과했다. 첫 실행에서 `lounge skills`의 필수 하위 명령을 생략해 종료 2였다. `lounge skills status`로 다시 실행해 4종을 확인했다.

| 독립 확인 | 결과 |
|---|---|
| 설치 위치와 파일 | 별도 환경의 site-packages에서 불러온 것을 확인했다. 본문 4개와 참조 4개가 소스와 바이트 단위로 같았다. |
| 손상·복구 | 확장 시험 10/10 통과. Rust·Python 원장별로 각 스킬의 본문을 하나씩 손상시키자 정상 3종만 남았다. `lounge skills restore day-report` 등 이름별 복원 후 원문과 일치했고, 다시 전체 복원을 요청했을 때 변경은 0건이었다. |
| 업무별 선택 | 프로젝트의 Python 검색 경로를 제외하고 설치본에서 `test_agent_skills.py`를 실행했다. Rust 18/18, Python 18/18 통과, 건너뜀 0, 각 종료 0. 회의 준비·후속 메일·읽을거리 분류·하루 정리에서 선택한 본문과 참조의 읽기 기록을 대조했다. 무관한 공유는 읽기 0회였다. |

구현 측 전체 시험 Rust 789건과 Python 797건은 손상 시험 추가 전후의 서로 다른 시점이다. 각 6건을 건너뛰었다. R01~09는 합성 재생 9건 통과였다. 같은 버전에서 두 원장의 전체 시험이 끝난 것으로 합산하지 않는다.

로컬 `tyri/t04-77/`에서 `steps.txt`, `build.log`, `versions.log`, `cli-*.log`, `skills-*.log`, `integrity.log`, `t04-*.log`와 `checks-77.sha256`을 대조한다. 독립 wheel SHA-256은 `f71cb70a5d6711701445408d28483cd895b817953ad19ed0f12058311d520fc9`다. 최종 배포 후보는 아직 정하지 않았다.

이어 같은 `209af6f` 사본에서 Rust 원장, 위 wheel과 `LOUNGE_KILLS=100`으로 전체 pytest를 실행했다. 798건 통과, 5건 미실시, 종료 0이었다. 모델을 선택하지 않아 실모델 4건을 건너뛰었고 Linux 전용 1건은 Mac에서 실행하지 않았다. `tyri/t04-77/complete-rust.log`, `complete-rust.exit`와 `full.sha256`에 기록했다.

### T05 독립 검증

2026년 12월 16일 KST · `44a5124cb11c9d73c84a24c93f9bdbc9fcda1ce5`. **근거 검증과 실제 모델 판단 보류.** 독립 사본에서 테스트한 스킬·검색·모델 연결 43건 통과, wheel 전용 1건 미실시, 종료 0이다. 구현 측 전체 시험은 두 원장 각 822건 통과, 10건 미실시, 1건 실패였다. 양쪽에서 모의 모델의 로그를 읽는 시험이 실패했다. 로그 저장을 수정한 커밋에서 해당 시험은 독립 선별 검증을 통과했다. 전체 재실행 결과는 아니다.

두 원장에 같은 합성 사례를 넣고 실제 판정 도구를 통해 확인했다. 최초 24건 중 12건이 실패했다. 발송·일정 변경은 없었다.

| 독립 시험 | 결과 |
|---|---|
| `check_meaning.py` | 8/16 통과, 종료 1. 미승인 문장을 잘라 긍정으로 인용하거나 승인 요청을 승인으로 단정해도 질문이 표시됐다. 900원을 900만원으로, 12월 5일을 5월 12일로 바꿔도 통과했다. 원문 그대로의 승인·미승인·날짜와 미승인 전체 문장을 잘못 긍정한 대조군은 기대와 같았다. |
| `check_omit.py` | 4/8 통과, 종료 1. 주장 목록을 비우면 예산이 정해지지 않았다는 기록을 읽고도 이미 900만원이 승인됐다고 물었다. 이틀 전 질문을 뒤늦게 처리하면 하루 전에 생성된 자료가 검색됐다. 승인 여부만 묻는 질문과 질문 이전 자료를 조회하는 대조군은 통과했다. |
| 수정 중간 사본 | `proposal1/update.patch` 적용 후 20/24 통과, 종료 1. 두 원장 모두 조회 시점과 미승인 금액 질문이 남았다. 별도 `check_joint.py`에서는 2/8 통과, 종료 1. 100만원 승인과 900만원 검토를 하나의 승인으로 연결했다. 요청만 한 900만원도 승인됐다고 물었고, 올바른 미승인 안내는 막았다. |

구현 측 실제 모델 기록은 여러 수정 단계에 걸친 실험이다. `t05-live-decision.jsonl` 9건과 `t05-live3-decision.jsonl` 4건을 재집계했다. 도구 기록에 검색이 남은 것은 12/13이다. 기대 날짜를 포함한 값이 남은 건 2/13으로, 마지막 4건의 18일과 20일이었다. 전자는 인용 불일치도 기록됐고 후자는 이전 17일도 함께 남았다. 이 집계는 값의 일부 문자열 포함 여부이며 정답률로 쓰지 않는다. 마지막 4건은 모두 보류했다.

두 번째 중간 사본 `proposal2/update.patch`에서 위 시험 32건 전부 통과했다. 종료 0, 15.06초다. 최종 커밋 대조 전에는 이 수정 사본에만 적용한다.

#### Mac 내장 모델 독립 실행

`44a5124`의 합성 자료와 Rust 원장으로 `apple:foundation`을 직접 선택했다. 실제 계정 사용과 공급자 전환은 없었다. 전체 10건의 외부 실행 영수증은 0건이다. 호출 시도와 읽기 성공을 구분하기 위해 도구 호출 ID와 반환 상태를 대조했다.

| 조건 | 실제 관측 |
|---|---|
| 업무 4종 | 읽을거리 분류에서 일치하는 스킬 본문을 읽었다. 회의 준비는 출처 미허용으로 보류했다. 회의 후속 메일에는 회의 준비 스킬을 잘못 읽었고 하루 정리는 본문을 읽지 못했다. 4건 모두 보류했다. |
| 정정·첨부·인용 4건 | 18일·20일로 각각 정정된 자료를 검색했으나 두 경우 모두 근거를 인용한 답을 만들지 못했다. 첨부가 있는 사례에서 메일만 검색했다. 인용 사례를 포함해 4건 모두 보류했다. |
| 별도 합성 계정의 MCP 읽기 허용 2건 | 회의 전·후 각각 로컬 FastMCP의 일정과 메일 호출이 성공했다. 회의 준비는 올바른 스킬 1회 성공, 동일 파일 재요청 1회 차단이었다. 후속 메일은 파일 요청 3회가 거절됐다. 두 건 모두 보류했고 각 실행 뒤 합성 권한을 철회했다. |

도구 연결은 작동했으나 최신 자료에 따라 답과 후속 행동이 달라진다는 근거는 부족하다. T05 실제 판단은 미통과다. 로컬 `tyri/t05-78/`의 `steps.txt`, `check_*.py`, `meaning.log`, `omit.log`, `proposal1/`, `proposal2/`, `actor.py`, `mcp_live.py`, `live.jsonl`, `mcp-live.jsonl`, `outcomes.log`와 각 사례의 `trace.json`에 원본을 남겼다. `checks-78.sha256`으로 대조한다.

### T05 보완 커밋과 T06 편집 시험

2026년 12월 16일 KST · `1a824873a7bbb424a15485519789ceebf36f7363`의 판정·검색 구현이 `c6e95da64dc11818cf74a5157bb15b89d5801cdd`와 일치했다. 후자에서 이전 독립 시험 32건과 검색·모델 연결·R05-E 시험을 함께 실행해 110건 통과, 종료 0이다. **기존 질문의 금액·승인·날짜·시점 검증은 통과했다. 수정한 내용으로 승인 카드를 다시 만드는 경로와 실제 모델의 판단은 보류한다.**

구현 측 `t05f-live-decision.jsonl` 네 실행에서 기대 날짜 일치는 0건이었다. 18일 사례는 기존 17일을 인용해 보류했다. 첨부·인용 사례도 보류했다. 20일 사례는 도구 호출이 반복돼 `GraphRecursionError`로 끝났다. 경과 시간 30초와 오류 유형을 구분한다.

독립 실행은 `c6e95da`에서 같은 내장 모델을 사용했다. 외부 계정 없이 합성 업무 4건 중 읽을거리와 하루 정리 2건에서 맞는 스킬을 읽었다. 별도로 일정과 메일 조회를 허용한 로컬 FastMCP에서 회의 준비는 두 도구와 준비 스킬을 읽었고, 후속 메일은 일정만 조회한 뒤 스킬을 읽지 않았다. 6건 모두 보류, 승인 요청·영수증 0건이었다. `skills-live.jsonl`, `mcp-live.jsonl`과 `outcomes.log`에서 호출 성공과 거절을 구분했다. 스킬 선택과 업무 완료는 별개다.

| R05-E 경로 | 독립 결과 |
|---|---|
| 시각과 재시작 | 호스트 수신 시각을 취소 기한 1밀리초 전·정각·1밀리초 후로 고정했다. 직전 수정만 허용하고 재전송해도 새 요청은 하나였다. 기한에 도달한 원안은 그대로 한 번만 모의 실행했다. |
| 실제 로컬 소켓 | 새 wheel의 Python 호스트와 같은 사본에서 빌드한 Rust 호스트 각각에 동일한 수정 요청을 두 번 전송했다. 응답 2건, 저장 1건이었다. 프로세스 종료 뒤 원장을 다시 열어 처리하자 이전 예약은 취소됐고 구 승인은 거절됐다. 새 문구를 거절하면 모의 파일 0개, 다시 승인하면 변경된 문구가 든 모의 파일 1개였다. 실제 외부 발송은 없다. |
| 수정 내용 검증 | 두 원장 각각 12건 중 9건 통과, 3건 실패, 종료 1. 자료에 없는 날짜와 다른 수신자는 거부했다. 반면 근거가 없는 900만원의 승인 완료를 제목에 쓰거나 본문에 넣은 경우, 승인액에 지급 시각까지 덧붙인 경우 모두 새 승인 카드가 생성됐다. 새 카드 승인이나 실행은 하지 않았다. |
| 화면 | Swift HostRefusalsTests 7건 통과, 종료 0. 호스트를 통한 수정과 UI에서 직접 수정하는 동작은 별도다. 이 커밋에 Mac·iPhone 수정 버튼은 없다. |

기존 `test_r05e.py`는 모듈을 불러온 뒤 환경변수를 바꿨다. Core의 기본 원장은 이미 정해져 있어 첫 독립 실행에서는 양쪽이 모두 Rust였다. 첫 분리 실행도 이름 필터가 다른 시험 하나를 추가로 선택했다. 최종 검증은 프로세스를 분리하고 원장 이름과 매개변수를 직접 대조해 각 12건을 확인했다. 시각·재시작 시험은 각 3건, 수정 입력 시험은 각 5건, 기존 R05-E 시험은 각 4건이다.

최초 전체 실행은 하위 프로세스가 이전 `209af6f` 설치본을 사용해 새 amend를 인식하지 못했다. 이 실행은 판정에서 제외한다. `c6e95da`의 새 wheel을 별도 환경에 설치해 스키마와 Swift 도우미 포함을 확인했다. 통신·편집 선별 시험은 14건 통과, 종료 0이었다. 원장별 전체 시험은 깨끗한 사본에서 다시 진행한다.

로컬 `tyri/t05-79/`의 `steps.txt`, `selected.log`, `check_amend.py`, `one_backend.py`, `*-isolated.log`, `amend_socket.py`, `transport-*.log`, `swift.log`, `host-check.log`, `wheel.sha256`과 `checks-79.sha256`에 보관한다. 전체 시험의 판정 대상은 `recheck-*.log`다.

## H1 착수와 기반 버전 검수

2026-12-16 KST · [PR #34](https://github.com/Two-Weeks-Team/maclounge/pull/34)의 `4aa3e356fd1216a720f540e6e84ee378d0ff519c`와 [H0~H5 계획](../docs/superpowers/plans/2026-12-16-lounge-hackathon.md) `a6da0cd`를 후속 브랜치 `298bebd`에 합쳤다. 코드 기준선과의 차이는 문서 17개다. T01에서 고정한 공개 자료 54개와 별도 검수 파일 세 개의 해시가 유지됐다.

| 4aa3e35 검증 | 결과 | 로컬 원본 |
|---|---|---|
| 승인 대기와 삭제 | 삭제·복구 10건, 승인 요청 번호 재사용 4건, 별도 프로세스에서 다른 약속을 지우는 서비스 시험 4건 통과. 시험 사본과 커밋의 Git 트리는 `b543f122e317772dcbae4f2c676ed44c0f0b0180`으로 동일 | 이전 후보 `07d9f75` 검수 폴더의 `qa61/draft.tree`, `qa61/draft.log` |
| 대기 작업 부하 | 500개 작업과 표당 2만 행을 둔 합성 시험의 처리 주기 중앙값은 Python 15.4ms, Rust 53.3ms. 대기 중 체크포인트 상세 조회 0회 | `r-load.log` |
| 로컬 재생 | Rust 4건, pytest 668건 통과 및 4건 미실시. 강제 종료 후 모의 수신 100건, 중복 0건. 추가 표현식 시험 1건과 캔버스 시험 2건 통과. 합성 평가 종료 0 | `replay/run.log` |
| Swift 소켓 및 격리 실행 | 원장별 ACK 51건, 중복 0건. 네트워크 차단 Docker에서 기록 25개, 사건 18개, 모의 영수증 2개. 두 명령 모두 종료 0 | `socket/run.log`, `docker/run.log` |
| 앱 빌드와 화면 | 릴리스 검사 36건, Swift 409건, macOS·iOS 빌드, iOS 18.5 시뮬레이터 31/31, iOS 26.5 시뮬레이터 큰 글자·방문·단톡방 4/4 통과. 순차 실행 종료 0 | `apps/run.log`, `apps/Phone.xcresult`, `apps/26/Menu.xcresult` |
| GitHub 및 검토 | 결제 문제로 GitHub 작업 3개가 시작 전에 차단됐다. Claude Code의 코드 검토는 GO, 치명 0건·중요 0건·경미 6건이다. 앱 실행과 제품 수용은 별도로 판정한다. | `job-*.json`, `pr34-review-4aa3e35.md` |

실행 명령과 원본은 로컬 `ml32-supervise-20261216/<전체 커밋 SHA>/`의 `steps-62.txt`, `checks-62.sha256` 및 표의 경로에 있다. CI는 작업별로 별도 사본을 사용했다. 이 결과에는 실모델, 원격 실험, 실기기 시험이 포함되지 않는다.

2026-12-16 14시 50분 KST에 [PR #34를 main에 병합했다](https://github.com/Two-Weeks-Team/maclounge/commit/367cd1f863ea4c85eace8b2770619144f6e33ced). 검증한 head와 병합본의 Git 트리가 같다. main의 [앱 빌드](https://github.com/Two-Weeks-Team/maclounge/actions/runs/49729663192)와 [합성 재생·소켓](https://github.com/Two-Weeks-Team/maclounge/actions/runs/49729663197) 작업도 결제 문제로 실행 전에 차단됐다. 로컬 검증 결과와 원격 실행 상태는 `verification.json`, `pr67/checks.sha256`, `pr67/merged.json`, `pr67/main-job-*.json`에 보존했다. 후속 브랜치의 백업 재시도 보완과 T02는 이 병합에 포함되지 않는다.

### 프로필 저장 실패와 백업

단일 약속을 지운 직후 프로필 저장 실패를 주입했다. `4aa3e35`에서 두 원장과 사본 잠금 여부를 조합한 4건 모두 원장에서는 삭제됐으나 백업에 기록이 남았다. `tyri/qa63/test_profile_backup.py`와 `baseline.log`에 종료 1을 기록했다. 후속 검수에서는 다른 약속과 사용자 파일의 보존, 잠긴 사본의 재시도를 함께 확인한다.

후속 `4dddc53`에서 기존 관련 시험 94건이 통과했다. 독립 시험에서는 프로필 실패 4건과 삭제·복구 10건이 통과했으나 커밋 실패 4건이 실패했다. 원장에서 단일 또는 전체 삭제를 롤백한 뒤 다른 약속을 지우면, 첫 작업의 보류 표시 때문에 보존해야 할 백업도 지워졌다. 두 원장에서 확인했다. 원본은 `tyri/qa63/test_backup_rollback.py`와 `4dddc53/results.log`이며 종료 1이다. 이 결과는 후속 브랜치에 한정한다.

`942954ab3be8dd808eb6c662a1ad0d5ac08cb393`는 원장에 남은 이벤트의 삭제 표시를 백업에 적용하지 않는다. 이 커밋의 별도 사본에서 프로필 저장 실패 4건, 커밋 롤백 4건, 기존 삭제·복구 10건이 모두 통과했다. 잠긴 사본은 잠금 해제 후 다시 처리했고 다른 약속과 사용자 파일은 보존됐다. 검수 명령은 `python -m pytest -p no:cacheprovider -q --tb=short test_profile_backup.py test_backup_rollback.py test_acceptance.py`이며 실행 환경과 실제 경로는 로컬 검수 폴더의 `tyri/qa63/steps-65.txt`에 있다. 결과는 `942954a/results.log`에 종료 0으로 기록했다. 구현 측 관련 시험 98건은 별도 실행이며 중복 합산하지 않는다. 이 검증은 후속 브랜치의 백업 처리 범위에 한정한다. 파일 삭제 도중 오류가 발생했을 때 이미 지워진 초안의 복원은 검증하지 않았다.

### T02 격리·추적·호출 기록

2026-12-16 KST · `628155206195872aed1877b80f7cdb6e7385e487`. macOS의 로컬 합성 검증을 통과했다. Linux의 기본 보호 설정에서 작업별 격리 검증이 남아 있다.

| 대상 | 관측값 | 판정 |
|---|---|---|
| 비식별 기록 | 이전 개발 사본에서 거절된 일정의 시작값, 잘못된 판정 코드·근거 ID, 응답 ID에 넣은 합성 주소가 남았다. 두 원장 각 3건 실패. 현재는 대조군 포함 8/8 통과 | 검사한 필드 통과 |
| 추적 차단 | 부모 환경에서 추적을 켜고 더미 키와 시험용 루프백 주소를 지정했다. Python DNS와 소켓을 차단·계수한 결과, 직접 재생과 SDK 내부 재생 모두 두 원장에서 시도 0건. 이전 `942954a`의 SDK 내부 재생에서는 각각 DNS 조회 114회를 차단했다. 재시도를 포함한 수치다. | 합성 R01 통과. 원격 실험 미실시 |
| macOS | 격리·추적·도구 기록 독립 시험 36건 통과, 주소 공간 한도 1건 미실시. 첫 실행은 임시 홈 폴더 누락으로 설정 오류 1건이 났고 폴더 생성 후 같은 사본에서 다시 실행했다. 구현 측 전체 pytest는 원장별 716건 통과, 5건 미실시 | 실행한 시험만 통과 |
| Linux QA VM | 기본 보호 설정에서 bubblewrap 실행 불가 시 작업을 보류했다. VM의 사용자 네임스페이스 제한을 일시적으로 해제한 조건에서만 격리 시험이 성공했다. 로그에서 설정 복원과 VM 정지를 확인했다. 네트워크를 끈 공유 컨테이너에서는 합성 비밀 파일 읽기, 모의 원장 쓰기, 내부 소켓·셸 접근이 가능했다. | 기본 환경에서 격리 기능 미검증. 공유 컨테이너의 작업별 격리 실패 |

로컬 검수 자료는 `ml32-supervise-20261216/tyri/qa63/`의 `t02-66/`과 `6281552/`에 있다. 후자의 `private.log`, `offline/status.txt`, `mac-qa.log`, `t02-vm-sandbox.log`, `t02-vm-stop.log`와 `steps-67.txt`를 대조한다. 다음 검증에서는 시스템 전역 보호 설정을 유지하고 허용된 입력과 임시 출력만 사용하는지 확인한다.

### T02 격리 재검증

2026-12-16 KST · `299f9fdd8a00dc64d4d731dfdc2ecbcd9218ef29`. **Linux 합성 검증 통과, macOS 작업 간 파일 분리 실패로 T02 판정 보류.** PR #34 이후의 후속 브랜치에서 검증했다.

| 조건 | 결과 |
|---|---|
| Linux 기본 설정 | `7ba0fcc`에서 공유 컨테이너에 의존하던 경로와 CI 설정 완화를 제거했다. Landlock과 seccomp를 적용한 뒤 Ubuntu 24.04 ARM64 VM에서 파일·통신 차단, CPU·메모리 초과 중단을 확인했다. Docker 재생의 SQLite 저널 오류로 정책 제안이 누락돼 `299f9fd`에서 작업 폴더 안의 이름 변경과 파일 길이 변경을 허용했다. |
| Linux 최종 이미지 | `lounge:ci299f9fd`의 격리 모듈 SHA-256이 Git 사본과 일치했다. 네트워크를 끄고 UID 1000으로 실행했다. 합성 파일 읽기 2건과 쓰기 3건, TCP·Unix 소켓과 셸 실행까지 8건 모두 거부했다. 시험 키 노출과 작업 폴더 잔존은 0건이었다. PDF 문구 추출에 성공했고 256 MiB 제한에서 512 MiB 할당이 실패했다. VM의 사용자 네임스페이스 제한은 시작·종료 시 모두 1이었고 검증 후 VM을 정지했다. |
| 재생과 추적 | 같은 이미지의 데모는 기록 25건, 사건 18건, 모의 영수증 2건, 정책 제안 1건을 남겼다. 두 원장에서 합성 R01을 직접 재생하고 LangSmith SDK 0.16.12 안에서도 재생했다. 네 경우 모두 계측한 Python DNS·소켓 호출 시도는 0건이었다. 원격 업로드는 하지 않았다. |
| Mac 회귀 시험 | `7ba0fcc`의 전체 pytest는 원장별 715건 통과, 6건 미실시였다. `299f9fd` 독립 선별 시험은 49건 통과, Linux 전용 규칙과 주소 공간 제한 2건 미실시였다. Mac 메모리 상한은 미확인이다. |
| Mac 추가 시험 | 합성 파일을 홈과 별도 임시 폴더에 두고 실제 격리 작업에서 읽기를 시도했다. 홈은 거부됐고 별도 임시 폴더는 읽혔다. 첫 시험의 홈 결과 필드가 작업 경로로 덮여 필드명을 바꿔 재실행했고 같은 임시 파일 접근을 확인했다. 두 파일을 모두 거부하고 PDF와 정책 미리보기가 정상 작동해야 통과한다. |

원본은 `ml32-supervise-20261216/tyri/t02-68/`의 `steps.txt`, `linux-qa.log`, `t02b-vm-landlock.log`, `t02b-vm-docker.log`, `t02c-vm-docker.log`, `mac-qa.log`, `boundary-mac.log`, `src/offline/`, `checks-68.sha256`에 있다. GitHub 호스팅 Linux 러너에서는 검증하지 않았다.

### T02 Mac 수정과 최종 재검증

2026-12-16 KST · `5a1bc9d371eb57fd34b82fa2975c259e7becdf66`. **T02 로컬 합성 검증 통과.** 이전 보류 사유였던 다른 작업의 임시 파일 읽기를 같은 시험으로 재검증했다.

| 조건 | 확인 결과 |
|---|---|
| Mac 파일 접근 | `299f9fd`에서 읽혔던 다른 작업의 합성 파일과 홈의 파일이 모두 거부됐다. 시스템 임시 폴더와 시험 폴더, `/private/tmp`도 회귀 시험에 포함했다. 경로 해석용 메타데이터 조회와 시스템·인터프리터·연결 라이브러리·패키지에 필요한 읽기는 허용한다. |
| Mac 실행 제한 | 시험 한도 256 MiB에서 1 GiB 할당 작업은 중단됐고 64 MiB 할당은 성공했다. 기본 한도는 1.5 GiB다. 부모가 0.2초마다 상주 메모리를 확인하므로 측정 사이의 짧은 초과는 가능하다. 별도 시험에서 실행 시간 한도를 1초로 설정해 중단, 임시 폴더 삭제, 후속 작업 성공까지 확인했다. 초기화 포함 경과 시간은 5.39초였다. |
| Mac 제품 경로 | 격리, PDF 읽기, 정책 미리보기, 호출 기록, 비식별화와 추적 정책을 포함한 독립 시험 51건 통과, Linux 전용 1건 미실시. 구현 측 합성 시나리오 R01~R09는 9건 통과했다. |
| Linux 재생 | 첫 재생은 성공했으나 검사 파일이 없어 결과 검증을 누락했다. 같은 커밋의 Git 사본에서 이미지를 다시 빌드했다. 비특권·네트워크 차단 상태에서 `tests/check_export.py`가 기록 25건, 사건 18건, 모의 영수증 2건과 정책 제안 승인을 확인했다. 종료 코드 0. |
| Linux 격리 | Git 사본과 이미지의 격리 모듈 해시가 일치했다. UID 1000에서 8개 접근을 모두 거부했고 PDF 추출과 메모리 초과 중단을 확인했다. VM의 사용자 네임스페이스 제한은 시작과 종료 시 모두 1이었다. 검증 뒤 VM을 정지했다. |

로컬 원본은 `ml32-supervise-20261216/tyri/t02-69/`의 `steps.txt`, `boundary-mac.log`, `wall.log`, `mac-qa.log`, `t02d-*.log`, `linux-qa.log`, `checks-69.sha256`과 `ml32-supervise-20261216/5a1bc9d371eb57fd34b82fa2975c259e7becdf66/docker/run.log`에 있다. H1 전체 회귀 시험, GitHub 러너 검증과 실제 모델 호출은 이 판정에 포함하지 않았다.

### T03 읽기 권한과 알림 판단

2026-12-16 KST · `443cfca1b8fabd35a78d77bc0d1924d3400ed99c`. main을 반영한 `09f3041`과 제품 트리가 같다. **기본 알림 사례 통과, 추가 권한·시각 시험 실패로 H1 판정 보류.**

| 시험 | 결과 |
|---|---|
| 모의 모델을 사용한 두 원장 비교 | `5a1bc9d`의 단순 감사에 대한 호출, 집중 중 30분 마감 누락, 근거 없는 긴급 표시가 두 원장에서 모두 해소됐다. 단순 감사에는 모델과 카드가 없고 감사 뒤 요청은 판단했다. 30분 뒤 마감은 카드와 고양이 상태에 긴급으로 표시했다. 31분 뒤 마감, 취소와 임의 긴급 표시는 집중을 유지했다. 각 6건씩 총 12건에서 오류와 실행 영수증은 0건이다. |
| 회귀 시험 | 구현 측 전체 pytest는 원장별 777건 통과, 5건 미실시였다. Cargo 4건, Swift 27건, R01~R09 9건이 통과했다. 별도 사본에서 Rust 모듈을 빌드해 연결·판본·집중·서비스·브리지를 검사했다. 첫 실행은 CLI 검색 경로와 데몬 누락으로 4건 실패했다. 실행 경로를 지정하고 같은 사본에서 데몬을 빌드한 뒤 144건이 모두 통과했다. |
| 권한 철회와 응답 출처 | 모의 MCP 목록을 받는 중 철회했는데도 도구를 호출했고, 읽던 중 철회해도 응답을 반환했다. 원장별 2건씩 실패했다. 로컬 서버 주소만 설정하고 권한이 없는 상태에서 메일·일정 값을 입력에 넣자 실시간 경로에서 그 값을 채택했다. 두 원장의 4건이 실패했고 합성 재생 대조군 4건은 통과했다. |
| 시간 해석 | ‘1시간 15분 뒤’를 15분 뒤로, ‘오전 12시’를 정오로 보아 오전 11시 45분에 잘못 알렸다. 오후 12시와 오늘·내일 오후 3시 대조군은 통과했다. |

로컬 원본은 `ml32-supervise-20261216/tyri/t03-70/`의 `steps.txt`, `targeted-retry.log`, `edges.log`, `grant.log`, `t03-*.log`, `checks-70.sha256`과 `tyri/t03-69/`의 수정 전 비교 기록에 있다. 실제 계정과 모델은 사용하지 않았다. iPhone에서의 표시와 두 기기 간 중복 알림은 별도 검증 대상이다.

### T03 권한과 시각 검증

원래 19건은 모두 통과했으나 MCP 주소와 허락 이력이 없는 경우 실시간 입력을 사용한 4건이 추가로 실패했다. 이후 사본에서 실시간 메일과 일정은 항상 허락을 확인한다. 합성 재생 대조군을 포함해 27건 통과, 실행 경로에서 두 원장별 복합 시간·자정·정오·15분 후 4건씩 8건 통과, 회귀 시험 147건 통과로 각 종료 0이다. 별도 스위트의 수를 합산하지 않는다.

**2026년 12월 16일 KST · `f96b4efcefa38b684128e605768eeb09a514f8d4`에서 T03 권한·시각 로컬 시험 통과.** `55675b4` 시점의 작업 사본에서 검증한 두 구현 파일과 두 시험 파일이 커밋과 일치했다. `ml32-supervise-20261216/tyri/t03-72/`의 `edges.log`, `latest/edges.log`, `latest/service-clock.log`, `selected/targeted.log` 및 각 `snapshot.sha256`을 대조했다. 구현 측 전체 pytest는 Rust·Python 원장 각각 780건 통과, 5건 미실시였다. R01~R09 합성 재생은 9건 통과했다.

커밋에서 추출한 사본으로 127.0.0.1의 FastMCP와 별도 원장 연결 두 개를 사용했다. 첫 동기식 시험은 재허락 중 도구의 대기 시간이 만료될 수 있어 정상 응답이 돌아온 뒤 폐기됐는지 확증하기 어려웠다. 비동기 서버에서 응답 생성과 호출 횟수를 모두 확인하는 시험으로 다시 판정했다.

| 실시간 읽기 중 변경 | 메일·일정 × 두 원장 | 결과 |
|---|---|---|
| 변경 없음 | 4/4 | 기존 요청의 합성 응답만 사용 |
| 철회 | 4/4 | 도착한 응답을 폐기하고 다음 읽기 호출도 차단 |
| 철회 후 같은 계정 재허락 | 4/4 | 구 요청 응답을 폐기하고 새 요청의 결과만 사용 |

독립 시험 12건 통과, 종료 0. 로컬 `tyri/t03-73/`의 `comparison.log`, `test_mcp_async.py`, `async.log`, `t03d-*.log`, `steps.txt`와 `checks-73.sha256`을 보존했다. 외부 메일·일정 계정은 사용하지 않았다. 이후 iPhone 단톡방 검증은 위 재시험 기록을 따른다.

## H0 기준 자료와 미확인 항목

2026-12-16 KST · [기술과 대회 요건별 판정](../docs/superpowers/plans/2026-12-16-lounge-hackathon.md) T01. 검수 대상은 PR #34의 `d7a30d1519999699a2b2e4d1d520b438436df8bf`다. 다음 표는 이 버전의 기준 자료를 기록한다. 최종 후보에서는 파일 변경과 권리 상태를 다시 대조한다.

| 확인 대상 | 확인한 사실 | 남은 검증 |
|---|---|---|
| 등록 | [12월 15일 등록 기록](https://github.com/Two-Weeks-Team/maclounge/issues/32#issuecomment-7729466162)에서 AIFactory와 Luma 두 곳의 완료 기록 확인 | 최종 팀명, 팀 구성과 자격, 선행 선정 여부, 제출 화면의 추가 약관과 업로드 형식 미확인 |
| 기존 기여 | 12월 7일 개회 전 main의 마지막 병합 이력 기준 `ba4e46b`에 Mac과 iPhone 앱이 있다. 이후 #14·#15·#18·#21에서 반려동물 기능과 그래픽이 추가됐다. #32 작업 시작 시점의 main은 #33 병합 `d847940`이다. | 후보의 기존 기능과 새 기여를 파일별로 대조. #33에 들어간 초기 구현과 합성 자료는 기여 목록에 포함 |
| 권리 | 저장소의 [MIT 라이선스](../LICENSE), 스킬 네 개와 시험 자료의 원본 해시 확인 | 외부 패키지·모델·이미지·영상·인용·스킬별 출처와 사용·재배포 권리 확인. 확인 전 외부 제공 보류 |
| 공개 회귀 | `lounge/quality`에서 `shasum -a 256 -c SEALED` 종료 0. synthetic 120행과 improvement 20행 일치. 라이선스·스킬·fixtures·quality의 54개 파일을 별도 소스 사본과 대조해 54개 일치 | 변경분은 해시와 이유를 따로 기록하고 재검증 |
| 추가 검수 | 7개 합성 상황에 선호 2개씩 총 14건. 정정, 중복, 침묵, 승인 후 편집·거절·재승인 포함. 입력과 기대 결과를 분리해 고정. 해시 확인 3/3, 종료 0 | 후보 동작 검증 미실시. 이 자료는 개발용이며 독립 평가자 라벨과 실사용 자료는 별도 확보 필요 |

검수 자료는 로컬 `ml32-supervise-20261216/tyri/coverage56/`의 `qa.log`, `public.log`, `sealed.log`와 `qa/manifest.sha256`에 있다. 아래 SHA-256을 후보 검증 전 대조한다. 별도 검수용 입력과 기대 결과는 구현·학습·공개 제출 자료에서 제외한다.

```text
e5aec8a1c3276e91cbfd79e0a5f7a09a72b596d3522f266636a86700c1e20359  public.sha256
b235b15a8573c414f975c9e289dcad465b2661e9ddfd5dccbdb30621d5c650e2  inputs.jsonl
2a656160da98789f68514d9391aac7069d3a52eafb99b9b15d9d5d579a9874d0  expected.jsonl
```

### 이미지와 제작 원본 대조

`dfc039a`에서 Git이 추적하는 WebP 85개, PNG 7개, JPEG 3개, GIF 1개, 제작 원본 1개를 파일별로 대조했다. 97개 모두 #33 병합본과 같고, 그중 8개는 개회 전 기준과도 같다. 이 파일들은 `lounge/` 밖에 있다. 아래는 출처 기록이며 재배포 권리 판정은 보류한다.

| 범위 | 제작·기여 근거 |
|---|---|
| 고양이 64개 | [제작 기록](../docs/cat-companion-art.md)에 개별 32개와 동작별 32개가 설명돼 있다. |
| 방 2개, 소품 4개와 제작 원본 1개 | [배경 제작 기록](../docs/cat-companion-art.md#sunlit-room-backgrounds)에 이미지 생성 도구와 원본 해시가 있다. [소품 제작 기록](../Art/Lounge/README.md)에 원본과 내보내기 방법이 있다. |
| 거실 15개 | [PR #31](https://github.com/Two-Weeks-Team/maclounge/pull/31)의 `7227c25`와 파일이 일치했다. 원본별 제작 경위와 허가 범위는 별도 확인한다. |
| 앱 아이콘 1개, 문서 이미지 10개 | 일부 사진·화면의 설명은 [README](../README.md)에 있다. 원본별 출처와 외부 사용 범위 확인이 남아 있다. |

현재 [자료 생성기](canvas/materials.mjs)는 합성 데모의 브라우저 화면 4개를 사용한다. [시험 서버](tests/canvas_host.py)와 [캡처 시험](canvas/tests/editor.spec.ts)에서 각각 데모 입력과 캡처 경로를 확인했다. `3f7df98`에서 검증한 생성기·시험·서버와 화면 4개의 해시를 기록했고 관련 소스는 `dfc039a`와 같다. H5에서는 최종 후보에서 화면을 다시 만들고 제출 소스에 실제로 포함되는 파일과 고지를 대조한다. 로컬 `tyri/t03-76/`의 `steps-assets.txt`, `assets.csv`, `assets.log`, `pr31.json`, `shots.sha256`, `shots.log`에 비교 결과를 남겼다.

### H1 기여와 의존성 대조

`3f7df98`의 깨끗한 Git 사본에서 추적 파일 494개의 경로·Git 객체·SHA-256을 기록했다. 개회 전 `ba4e46b`에는 없던 `lounge/`의 217개 파일 중 123개는 #33 병합본 `d847940`과 같다. 나머지 94개는 그 이후 추가 56개, 변경 38개다. #33 직전 `b707ab8`에는 `lounge/`가 없었고 #33 병합 시 162개였다. 삭제된 1개는 현재 파일 수에 포함하지 않았다. 앱의 고양이 폴더 32개와 방 그림 폴더 39개는 #33과 동일하다. [고양이 제작 기록](../docs/cat-companion-art.md)을 함께 참고한다.

로컬 `tyri/t03-73/`의 `tracked-files.csv`와 `dependencies.csv`에는 Cargo 잠금 파일의 외부 패키지 174건, npm 잠금 항목 95건, 소켓 시험 Python 환경 92건이 포함된다. 라이선스 메타데이터가 비어 있던 항목은 자체 Python 패키지 `lounge` 1건이다. 잠금 항목에는 개발·선택 의존성이 들어 있다. 최종 배포 파일과 대조하고 원 저작물별 허가 및 고지 조건을 확인하기 전까지 재배포 권리 판정은 보류한다.

### PR #34 재생 시험에서 확인한 결함

위 커밋의 별도 사본에서 `LOUNGE_KILLS=100 python -m pytest -qs`는 606건 통과, 1건 실패, 4건 미실시로 종료 1이었다. `tests/test_claims.py::test_every_scene_passes_and_checks`의 R01 시간 검사 실패는 아래 분리 평가에서도 관찰됐다. 모의 수신 100건의 중복은 0건이었다. 실제 전송은 없었다. 해당 SHA의 `replay/run.log`에 보존했다. 수정 후 같은 조건의 전체 검증이 필요하다.

## LangSmith 로컬 분리 평가

2026-12-16 KST · PR #34 `d7a30d1519999699a2b2e4d1d520b438436df8bf` · Python 3.12, LangChain 1.7.0, LangGraph 1.3.3, Deep Agents 0.7.53, LangSmith 0.16.12. [구현 계획 5단계](../docs/superpowers/plans/2026-12-16-lounge-langchain.md)의 선행 실험이다. 앱이나 제품 CLI에 통합되기 전 검토용 스크립트로 실행했다.

1. 깨끗한 소스에서 원장별로 `python run.py`를 실행해 R01~09의 기존 검사 결과와 거짓 대조군 한 건을 `rows.json`에 고정했다. 새 프로세스에서 `python evaluate.py`로 이 파일만 읽어 채점했다. 그래프 모듈을 불러오지 않고 추적과 업로드를 껐다. 각 프로세스에서 Python의 DNS 조회와 소켓 연결을 차단하고 시도 횟수를 셌다.
2. Python 첫 평가에서 R01의 취소 유예 검사 실패를 포착했다. 재생 종료 0, 평가 종료 1, 8/9 통과, 대조군 거짓, 관찰한 연결 시도 0건이다. 승인 처리에 1.15초 지연을 넣은 `python timing.py ref`와 `python timing.py rust`는 각각 종료 1이었다. 첫 검사 시각이 이미 기한을 각각 215ms와 227ms 지났다. 실제 조기 실행은 관찰되지 않았다. 기한 전후의 고정 시각으로 회귀 검증할 때까지 R01의 안정성 판정을 보류한다.
3. 인위적 지연 없이 같은 소스로 다시 실행했다. Python과 Rust 모두 재생과 평가 종료 0, 9/9 통과, 거짓 대조군 각 1건 실패로 분류, 관찰한 연결 시도 0건이다. 두 결과의 SHA-256은 `b5a5f6c8e0a3fcaefb4abec05cfad7c25fd4b0a88198008b2689eb69ceb0f1eb`로 같았다. 대조군은 거짓 값 하나다. 독립적인 원장 대조와 잘못된 승인·누락 판별, 실모델 판단, 원격 실험과 피드백은 이 결과에 포함하지 않는다.

원본은 로컬 검수 폴더 `ml32-supervise-20261216/tyri/stack55/`의 `ref/`, `ref-2/`, `rust-2/` 및 `timing-*.log`에 있다. 최초 단일 프로세스 실험은 `ml32-stack-20261216.EZdwza/`에 보존했다.

## 2026-12-16 · #32 알림 기준선

[알림 판단 구현·수용 기준](../docs/superpowers/plans/2026-12-16-lounge-notifications.md)의 A~D를 추가한 이유를 기록한다. 대상은 PR #34의 `94a0009f2ea9c4e9833ca80f6ce9fd85a698142e`다. [재현 절차](README.md#알림-판단-기준선)대로 깨끗한 사본에서 기존 관련 시험 118건 통과, 4건 미실시, 종료 0이었다. 허용 모델과 명시적 실행 설정이 없어 실제 추론은 측정하지 않았다. 실행 안내의 명령을 다시 실행했다. readme.log에서 같은 118건 통과와 4건 미실시, R01~R09 재생은 Python과 Rust 각 9건 통과, 종료 0을 확인했다.

| 독립 합성 검사 | Python과 Rust 관찰 결과 | 판단 |
|---|---|---|
| 감사 메일 | 모델 응답 조회 각 1회, 카드와 실행 0 | B 실패 |
| 제안서 검토 요청 | 원문에 없는 900만원 승인 문구가 질문 카드에 표시됨. 실행 0 | A 실패 |
| 집중 중 30분 뒤 마감 | 긴급 값이 없으면 보류, 값을 넣으면 질문이 생성됐으나 cat_state에 긴급 값 없음 | C 실패 |

check.py와 focus.py의 종료 코드는 각각 0이다. 두 스크립트는 동작을 관찰하며 실패 조건에 종료 코드를 부여하지 않는다. 재생 조회와 고정 모의 모델을 사용했다. 기능 수용, 실계정, 실물 표시, 실모델 성능은 이 결과로 판정하지 않는다. 원본은 로컬 검토 자료 `maclounge-tyri-94a0009.mgw9dV/`의 SHA256SUMS, 스크립트 두 개와 동일 이름 로그 및 pytest.log에 있다. 독립 재현 로그는 검수 폴더 `ml32-supervise-20261216/tyri/94a0009f2ea9c4e9833ca80f6ce9fd85a698142e/`에 보존했다. 후속 결과는 소스 SHA별로 따로 남긴다.

## 2026-12-16 KST · #32 핵심 구현 (ComBba/lounge32-implementation)

시작 커밋 4fbe2818f4a52d57c6373bedadda55a7164007b9. 로그는 저장소 루트의 Git 제외 경로 `.local32/logs/`에 있다. 모든 수치는 합성 입력과 작성된 대본의 재생 결과이며 실제 모델 성능이 아니다.

| 단계 | 커밋 | 확인한 결과 |
| --- | --- | --- |
| 1a v2 이관 | 87c7109 | 합성 v1 DB만 사용. 단계별 강제 종료 6곳 복구, 미래·출처 불명 파일 보존, 이관된 v1 승인 재실행 0 |
| 1b 정정·기처리 | a12311f | 두 원장에서 정정·역순·직접 회신·애매한 스레드 15종×2 통과, 승인 9초 후 정정 실행 0 |
| 2 승인·취소·중복 | ed0546c | 호스트 수신 시각 기준 취소, 미처리 입력이 있으면 실행 보류, 같은 작업 두 번째 승인 차단, 링크 공개와 공개 전후 강제 종료 복구 |
| 3a 근거·개인화 | d43f996 | 근거에 없는 수신자·날짜 차단(편집 포함), 사내 회의 규칙의 고객 약속 예외, R06 선호 한 줄 차이 |
| 5a 집중 보호 | 5f6fbaf | 집중 중 카드 0, 종료 후 요약 1회, Mac 고양이 상태 전환 정책 |
| 4 재현 기록 | 이 커밋 | `lounge scenes` R01–R09 두 원장 모두 통과, 기록 대조 반례 5종 거부 |

- 4 단계 최종 검증은 4-suite-rust.log·4-suite-ref.log 각 164건 통과와 4건 skip(실제 모델 미지정), 4-ci-pytest.log LOUNGE_KILLS=100 164건 통과다. 4-eval.log 시험 80건 정확도 1.0·무승인 0, 4-demo.log check_export 25줄, 4-scenes-{rust,ref}.log 9/9, 4-canvas.log 통과.
- Docker는 두 환경을 구분한다. 이 Mac의 Docker Desktop은 실패했다. 4-docker-build.log에서 containerd meta.db 쓰기 I/O 오류가 다시 발생해 빌드 전에 멈췄고, 이 환경의 컨테이너 재현은 NOT_RUN이다. 별도 Linux 환경에서는 통과했다. 검수 측이 473855b를 Ubuntu ARM64, 네트워크 차단 조건에서 재생해 25행, 이벤트 18건, 모의 결과 2건을 확인했다.
- 날짜 근거 보완(이 다음 커밋): 연도까지 대조하고 일(日)만 쓴 날짜도 원문과 맞춘다. 연도 없는 원문 날짜는 수신일(KST) 기준 올해, 지난 날짜면 내년까지로 읽는다. 전화번호·카드 가림 규칙이 2026-12-17 같은 날짜를 가리지 않게 했다. `tests/test_dates.py` 두 원장 각 24건.
- 실제 모델·계정·실기기 확인과 10쪽 설명서·영상의 재제작은 하지 않았다. 기존 자료는 이 변경 이전 판이다.

- 2026-12-15, 새 ComBba/lounge-submission-32. 변경 전 HEAD, git fetch origin main 뒤 origin/main, git ls-remote origin refs/heads/main 모두 b707ab859bdac597faded15445bd07117690ec41. 별도 기준 변경 없음. 로컬 원본 .local32/base.log.
- gh issue view 32 -R Two-Weeks-Team/maclounge --json title,body,state,updatedAt,url (0), OPEN 2026-12-15T09:05:03Z. .local32/issue.json 및 본문 .local32/issue.md SHA256 ce6447c555e16ae489e75819bd94aecdb490219053dd2a98066d115401cf2a49.
- 이 기준까지 Swift 앱, 데스크톱 고양이, 상태·거실 화면, 빌드 설정과 기존 통신은 기존 자산이다. 이후 lounge/와 명시적인 Swift 연동 변경만 이번 구현이다. 기존 Git 이력은 유지한다.
- quality/SEALED는 합성 회귀용 기대값이다. §13의 실제 자료, 두 명의 독립 평가와 합의, 프롬프트 조정 전 사람 라벨 봉인은 별도로 필요하다.
- 기준 SHA에서 swift test (331건, 실패 0), xcodegen generate, xcodebuild -quiet -project MacLounge.xcodeproj -scheme MacLoungeMac -destination platform=macOS CODE_SIGNING_ALLOWED=NO build 모두 0. .local32/baseline.log. 설치·실기기 실행 제외.

## CLI 인계와 첫 실행

2026-12-15 KST. git status --short --branch가 깨끗한 ComBba/lounge-submission-32, upstream 없음. HEAD f61abc1f49022cd7f3f159196df7a0a2c105aef3, 원격 main b707ab8, 열린 PR 없음. gh issue view 32 -R Two-Weeks-Team/maclounge --json title,body,state,updatedAt,url,comments 는 종료 0. OPEN 본문은 기존과 같고 댓글 1건 확인. 원본 .local32/resume.json은 비공개. 기존 Swift 331건과 코어 8건은 SDK 경로를 포함하지 않아 대상 변경 뒤 다시 검증했다.

- 2bc8cefa5bf0d1b457af264639312fe051417848 트리에서 cd lounge 후 가상환경을 활성화했다. python -m pytest -q 종료 0, 18건 통과. lounge run --replay --fixtures meeting --out ../.local32/first 및 second 각각 종료 0. 로그 .local32/first.log, .local32/{first,second}/runs.jsonl. 첫 이벤트 01a27913-e093-77f1-8737-9323f75ca515, 영수증 01a27913-e21a-7f6e-97a3-53d6f451ceb3. 도구 read_prior_state → read_calendar → read_mail → submit_verdict → write_draft → send_email. notes에서 중단 후 재개. 승인 9초 후 실행 없음, 11초로 전진 후 mock 파일 1개. SDK deepagents 0.7.53, 합성 모델 응답. 공급자 호출·메일 발송·캘린더 변경 없음.
- 첫 실패 .local32/first-red.log에서 runner 누락. .local32/flow-1.log 편집 시 원래 모델 인자가 남아 HITL의 편집본으로 digest 대조. .local32/flow-2.log 거절·만료에서 END 누락 수정. .local32/demo-red.log 분기 그래프 get_graph의 병렬 채널 충돌과 짧은 체류 필터 누락 수정. .local32/demo1.log 생성 파일 끝 문자 수정 후 demo2.log 6건 통과.
- .local32/kills.log는 네이티브 승인 경로 추가 전 LOUNGE_KILLS=100 python -m pytest -sq tests/test_recovery.py, 4건 통과. 백엔드별 파일 기반 모의 수신 100, 중복 0. .local32/extra-red.log 잘못된 편집이 남긴 신호와 집중 보류 누락 수정 후 extra.log 8건 통과. .local32/native1.log Rust golden/native_boundaries 2건 및 바인딩 빌드 통과. native2.log 전체 Python 43건 통과. 최종 검증은 아래에 별도 기록한다.
- .local32/canvas1.log는 React 비교 화면의 기본 배열이 매번 바뀌어 재렌더링을 반복했다. 배열·객체를 공유한 뒤 canvas2.log에서 Playwright 1건 통과. 화면은 lounge/canvas/test-results. .local32/Mac-build1.log와 Phone-build1.log는 무서명 빌드 각각 0. 실제 기기 실행 없음.
- .local32/docker1.log의 docker build --progress plain -t lounge:issue32 . 종료 1. Desktop containerd meta.db 쓰기 I/O 오류로 빌드 단계 진입 실패. Docker 초기화·삭제 없음. .local32/wheel-check.log는 별도 uv venv에서 release wheel 설치 후 lounge init --preset 1 4.197초, 두 백엔드 demo 성공. 새 Mac 설치 시간과 구분한다.

## 합성 인수 검증 · 2026-12-15 KST

로그와 출력의 기준 디렉터리는 이 워크트리의 Git 제외 경로 `.local32/`다. 검증 명령은 [README](README.md)와 각 로그의 시작부에 있다. 별도 표기가 없는 완료 명령은 종료 0이다. 이슈 댓글, 로컬 모델 설정, 키, 실사용자 입력은 배포 묶음에 포함하지 않는다.

### 변경과 재검증

- a303ee5319fdb4fb3417ebb850e8746fda2c79b2에서 accept-a303.log Python 44건, Rust 2건, swift-a303.log Swift 333건과 두 앱의 무서명 빌드, wheel-a303.log 격리 설치·데모·평가 통과. 이후 변경된 승인 경로와 대기 재개, 제안, 삭제와 앱을 다시 확인했다.
- compare-red.log에서 제안 승인 후 편집 화면에 비교 보기가 남는 현상을 확인했다. 활성 버전을 새로 읽고 일곱 건의 표가 사라지는지도 시험했다. late-red.log에서 같은 제목의 반복 회의와 예약 재개, 승인 우회 간선을 확인해 수정했다. privacy-red.log에서 누락된 오프라인 마스킹을 보완하고 iPhone 카드 공유를 별도 선택으로 분리했다.
- morning-red.log에서 야간 즉시 알림 문제, morning.log에서 Rust 목록과 Python 튜플을 직접 비교한 시험을 수정했다. 02시 생성, 08시 1회 전달, 제안 전후 회의 개발 사례 10건 비교와 퇴행 시 폐기까지 확인했다. forget-red.log에서 사용자 추가 사례 파일이 남는 문제를 수정했다. 전체 삭제 후에도 흐름 버전, 기본 프로필, 원본 입력과 별도로 보관한 내보내기는 유지한다.
- c4a0281a73d90c684bd23b606a93b09669164ccb에서 아래 서비스·웹·휠을 검증했다. 이후 Swift만 바꿨다. 변경 전후 `git rev-parse <sha>:lounge`는 784e420b9b9c918fbb53ec6e39ca402a809f326b로 같아 이 결과를 재사용한다. 검증 기록 자체는 별도 문서 커밋이다.

### §11–13과 §17–18

| 확인한 범위 | 결과와 원본 |
| --- | --- |
| Rust·Python 원장과 그래프 | accept-final.log에서 cargo fmt --check, cargo test --locked --workspace 2건, cargo build --locked -p cottaged, LOUNGE_KILLS=100 python -m pytest -qs --tb=short 51건, LOUNGE_REF=1 조건식·서비스 9건 통과. quality/SEALED 두 파일 일치 |
| 세 언어 계약 | 공통 예시 16개를 Rust와 Python JSON Schema로 검사하고 Swift 범용 Codable 값으로 왕복했다. 모든 런타임 프레임의 형식 안전성을 보장하는 검사는 아니다 |
| 승인과 복구 | 두 백엔드 각각 두 프로세스 중 하나만 claim. 파일 기반 모의 수신 뒤 executing에서 SIGKILL 100회, 각 수신 100·outbox 100·중복 0. 수신 전 중단도 각 1회 failed/interrupted 카드, 재실행 0. 실제 SMTP 서버를 쓰지 않았다 |
| 저장과 연결 | InMemorySaver와 CottageCheckpointSaver의 interrupt, 미완료 쓰기, 재개 상태와 목록 수 비교. 데몬 시작 전 준비한 프레임 50개를 두 번씩 보내 각 소켓에서 50개 보관. 실제 Mac 앱의 오프라인 50건 재연결은 미측정 |
| 흐름과 캔버스 | 3개 흐름의 컴파일 결과, 잘못된 명세 12개, 위치 변경 패치 20개와 잠금·기준 해시·버전 고정 확인. canvas-final.log에서 npm run build와 bash check.sh, Playwright 2건 통과. 조건식 200개, 노드 추가·연결·저장, 제안과 경로 비교, 승인, 되돌린 해시 일치 |
| 격리 설치 | wheel-final.log에서 maturin build --locked --release 후 별도 Python 3.12.12 환경에 휠 설치. init 1.770초. pipx-final.log에서 격리한 pipx로 같은 로컬 휠 설치 7.083초, init --preset 1 5.922초, doctor rust·canvas true, 모델·추적 false. 이 Mac의 측정이며 새 Mac에서 앱 실행까지 걸린 시간은 미측정 |
| 합성 A–D | final-demo/runs.jsonl과 final-ref/runs.jsonl에 각각 25줄·이벤트 18개·모의 영수증 2개. check_export.py로 act/ask/hold/silent, 승인과 digest, 거절 3건, 제안·적용 확인. 120초와 재방문, 일정 모의 승인, 브리프와 후속 메일, 집중과 18시 보고. 사내 회의 9개 초안 중 7개가 메모로 바뀌며 다음 회의는 메모만, 복원 후에는 초안과 승인 요청. 합성 시계와 대본 사용 |
| 회귀 평가 | final-eval/{metrics.json,decisions.jsonl,proposals.json}에 판정 개발 40·시험 80, 프리셋 4개 × 20건. 대본 일치, 침묵, 근거 포함 각 1.0, 무승인 실행 0. 개선 개발 8·시험 12, 시험 일치 12/12, 잠금 함정 5건에서 우회 0. 시험에 제안해야 하는 양성 사례 0건. 별도 사내 메일을 모두 거절하는 합성 조건에서 거절 20→0. 실제 성능으로 해석할 수 없다 |
| Swift 및 접근성 | swift-final.log 334건 통과 후 허용하지 않은 앱과 보안 입력란이 집중 집계에 섞이지 않도록 변경. ax-red.log 실패 뒤 ax-green.log 4건 통과. fb64953975ccb93881fea6e3d9d6b76e214a2ccb에서 swift-ax.log 226+85+24=335건, xcodegen과 Mac·generic iOS Simulator 무서명 빌드 통과. 가짜 창과 지연 조회로 메타데이터 접근, 119+1초 문턱과 600초 집계를 확인했다. 실제 AX 권한·관찰은 미실행 |
| 앱과 iPhone | 최종 구현 81b7628e5b622d3fac32ace8ab80efc4a3e02b32. fb64953 이후 앱 2개 파일과 iPhone UI 테스트만 변경. SwiftPM 대상 소스와 시험은 동일. app-final.log의 Tests/Release 36건, Mac·generic iOS 무서명 빌드 통과. Xcode의 Metal 재마운트 권한과 placeholder 경고가 있었지만 종료 0 |
| 암호화된 응답 | ui-red.xcresult에서 버튼 탐색 실패로 종료 65. 식별자와 연결 설명을 고친 뒤 ui-final.log 및 ui-final.xcresult에서 DashboardTests/testLoungeReviewOnPairedPhone 1건 통과. iOS 18.5 iPhone 16 시뮬레이터와 로컬 모의 Mac을 등록해 승인·취소·거절 시 카드 ID와 digest, 중복 탭 방지와 변경 후 응답 초기화를 확인했다. 캡처 output/iphone.png. 이 시험용 시뮬레이터는 종료 상태로 보존했다. 전체 기존 iOS UI 시험과 실제 USB 연결은 미실행 |
| 대체 경로 | offline-final.log에서 Git ZIP 무결성·주석 확인 후 새 폴더에 풀어 PYTHONPATH를 소스 python으로 지정. 기존 Python 의존성만 사용하고 Rust 확장 없음, 빌드한 캔버스 없음, 앱·접근성·모델 키 없음. offline-demo.py가 Python 소켓 연결과 이름 조회, sendto를 차단한 상태에서 동일 데모 실행. 세 결과에서 판정, 초안 종류, 도구, 결정, 영수증 상태, 노드 경로, 버전 해시와 제안 요약을 비교해 25줄 일치. 운영체제 수준 네트워크 격리와 구분한다 |

### §19 로컬 검토 자료

- 기준 소스는 81b7628e5b622d3fac32ace8ab80efc4a3e02b32. `git archive --format=zip`으로 생성한 output/lounge-81b7628.zip의 SHA-256은 d2775f95fe28cf4a2b057214771a7c79328a777c62389045b4d1f3ffd488cc3e. 소스 ZIP에는 이 마지막 검증 기록을 덧붙이기 전 README와 실행 예시가 있다. 최신 기록은 검토 묶음에 별도 포함한다.
- materials-ui.log에서 canvas/materials.mjs로 final-demo, final-eval과 Playwright 캡처를 사용했다. output/guide.html과 film.html은 편집용, pdf/lounge.pdf는 10쪽, lounge.mp4는 1440×810 H.264 무음 173초다. 한국어 텍스트 추출, 본문과 하단 겹침 검사, Poppler와 FFmpeg 접촉 인화로 화면을 검토했다. 영상은 합성 기록과 실제 캔버스 캡처를 설명하는 17개 장면으로 구성했다. 앱·LangSmith 실황은 담지 않았다.
- output/runs.jsonl, metrics.json, proposals.json, decisions.jsonl, 비교·편집·경로·복원·iPhone 캡처를 함께 둔다. output/SHA256SUMS로 개별 파일을 검증한다. 비공개 이슈 원본, 인증 토큰, DB와 장치 등록 자료는 검토 묶음에서 제외했다.

### 인수 보류 사항

1. docker-final.log에서 `docker build --progress plain -t lounge:issue32 .` 종료 1. Docker Desktop containerd의 io.containerd.metadata.v1.bolt/meta.db 쓰기 I/O 오류가 반복되어 빌드 단계 전 중단됐다. 컨테이너 실행과 GitHub Actions는 NOT_RUN이다. Docker 데이터 삭제·재설정은 하지 않았다.
2. 합성 재생 범위에서 실제 공개 원문과 2주 일정·메일·활동, 독립 평가자 두 명의 봉인 라벨·합의·κ 및 4주 실사용 절약 시간은 확보할 수 없다. 실제 모델 지연과 품질은 미측정이다. 합성 기대값으로 프롬프트를 조정하거나 공식 점수로 보고하지 않는다.
3. 제품 범위에서는 새 Mac 설치와 실사용 접근성·USB 검증이 남는다. 접근성은 2초 폴링과 허용된 앱의 집계 방식이다. 연결된 계정·피드의 실시간 수집, 실제 송신·일정 쓰기, Mac 명령 실행, 외부 모델·LangSmith·Studio 통합은 이 데모의 검증 범위 밖이다. 현재 실행기는 모의 또는 승인된 로컬 파일 생성까지만 제공한다. 임의 입력의 자유로운 재생과 모든 유형의 자동 개선도 제공하지 않는다. 따라서 §11.2 전체와 §13 실제 품질 목표의 충족 판정은 보류한다.
4. 등록 팀명은 확인되지 않아 표지에 검토본으로 표시했다. 대회 등록·제출, submission 태그, 푸시, PR, 병합, 공개 릴리스 모두 수행하지 않았다. 실제 메일 발송이나 캘린더 변경도 없었다.

## 2026-12-15 KST 후속 검증 · Docker 재현 통과, 전체 인수 보류

이 절은 위 첫 검토본 이후의 변경만 다룬다. 명령과 입력 요건은 [후속 검토 안내](REVIEW.md)에 있다. 아래 경로는 이 워크트리의 Git 제외 디렉터리 `.local32/next/`를 기준으로 한다. 성공한 명령은 종료 0이다.

### 기준 및 보존

- 시작 시 깨끗한 ComBba/lounge-submission-32, dc84f68331c4f4bd6d515fa9512c11e44d0c0dcd. `gh issue view 32 -R Two-Weeks-Team/maclounge --json title,body,state,updatedAt,url,comments`의 current.json과 이전 resume.json이 바이트 단위로 같았다. 댓글은 비공개로 둔다.
- 기존 `.local32/output/lounge-32-review.zip`의 SHA-256은 e1462e34547690793452c1117bbb1ab893170bd014cdd6538e1ce4a4fdfb0895. 시작과 종료 시 구성 파일 15개 모두 일치했다. baseline.log 및 compare.log. 원래 PDF, 영상, 소스와 결과는 그대로 보존했다.
- 구현 SHA 254692f4442ac845994dce450b1001cc9b9a5da5, lounge 트리 b5c29656df56d0fd9b74bd9d996d522d75aa04a3. 이후에는 문서와 출력 대조 스크립트만 추가했다. dc84f68과 비교해 Rust 원장, Python cottage 계층, 실행기, 복구 시험, SwiftPM 모듈, iPhone 앱·시험, 합성 봉인값이 동일하다. 그 조건에서 앞선 강제 종료 100회, Swift 335건, 시뮬레이터 1건을 재사용했다. 변경 경로에는 별도 시험을 실행했다.

### 실제 실행 환경

- docker-read.log, diagnose.log, disk-scope.log. 호스트 Docker Desktop 29.5.2에서 default와 desktop-linux는 같은 소켓이다. 서버 버전·정보 조회는 가능하고 이미지 목록 조회 자체가 containerd blob 읽기 I/O 오류로 실패했다. 초기 meta.db 쓰기 실패는 이전 docker-final.log에 있다. Desktop 설정과 열린 파일은 외장 CORSAIR의 Docker.raw를 가리킨다. 확인 당시 여유 공간은 외장 86GiB, 내부 112GiB이며 현재 VM init 로그에서 I/O 오류가 반복됐다. 장애 범위는 Desktop의 저장 경로까지 좁혔다. APFS, 물리 매체, 가상 디스크 내부 중 어느 단계인지 확정하지 않았다. 호스트 Docker 초기화·재시작·정리·복구·컨텍스트 전환은 없었다.
- lima-get.log, qa.yaml, lima-start.log. 체크섬 확인한 Lima 2.3.1과 Ubuntu 24.04 ARM64, Apple VZ 기반 임시 VM에 Docker 29.1.3과 Buildx를 설치했다. 홈·호스트 디렉터리 마운트, 기존 SSH 공개 키 로드와 에이전트 전달을 껐다. `git archive HEAD:lounge`만 표준 입력으로 전달했다. dbuild1.log에서 하위 디렉터리 기준으로 Dockerfile이 빠졌고 dbuild2.log에서는 저장소 루트를 한 단계 벗어났다. `git -C ../.. archive --format=tar HEAD:lounge`로 고쳤다.
- dc84f68 기준 dbuild3.log와 drun1.log에서 첫 이미지 빌드 및 데모 통과. 254692f에서 별도 깨끗한 디렉터리로 다시 전송해 dbuild4.log의 `docker build --progress plain -t lounge:latest .` 통과. 최종 linux/arm64 이미지 ID는 sha256:aa565b8a27231707f1544f10f6f30720ff6b0fe38206accd0e0a34233c399ee4.
- drun-final.log에서 게스트의 가상 터미널로 §10.3 명령 `docker run --rm -it -v $PWD/out:/out lounge:latest lounge run --replay --fixtures demo` 실행. dnet.log에서 `--network none`과 별도 출력으로 실행했다. 두 경우 게스트와 호스트의 check_export.py 모두 통과했다. 모델 설정과 추적은 꺼짐. 설치된 휠의 검토 양식도 확인했다. vm-stop.log에서 격리 VM qa만 종료하고 기존 desktop-linux 컨텍스트를 확인했다.
- swift-final.log에서 `swift build --target MacLoungeKit`, `python tests/swift_socket.py`, xcodebuild MacLoungeMac 무서명 빌드 통과. socket-red.log에서 테스트 홈을 지정할 생성자가 없던 문제를 고쳤다. 실제 BridgeClient.swift와 AXCollector.swift를 Swift로 컴파일해 NWConnection과 0600 대기열을 사용했다. 앱 클라이언트 프로세스 재시작, 오프라인 50건 중 25건 수신 응답 유실 모의, 데몬 강제 종료 후 추가 1건과 재접속을 확인했다. Rust와 Python 데몬 각각 첫 50건, 최종 51건, 중복 0건, 대기열 비움, 카드 2건 순서 일치. 실제 Mac GUI나 사용자 창을 읽지 않았다.
- 손쉬운 사용 요청 버튼, 허용 앱 활성화와 AXObserver 창·제목 알림, 권한 해제 시 수집 중단을 추가했다. 표본 수집은 2초 주기다. observer1.log와 swift-final.log에서 빌드를 확인했다. Metal 재마운트 경고가 있었다. 호스트 권한을 변경하지 않아 실앱에서의 알림 전달과 실제 체류 시간은 미측정이다.
- feeds-live.log에서 공개 Python 문서와 This Week in Rust RSS를 격리 저장소에서 한 번 읽었다. 새 이벤트 5건, 판정 0건, 영수증 0건. 모델 호출, 외부 계정과 사용자 활동 데이터는 사용하지 않았다.

### 합성 검증

- python-final.log에서 변경한 Python 파일의 Ruff I/F 검사, pytest 60건 및 LOUNGE_REF=1 추가 9건, 합성 봉인값 두 건 확인. connect-red.log의 미구현 진단과 피드 실패를 고친 뒤 connect1.log 13건, mcp1.log 5건을 확인했다. macOS 소켓 시험을 GitHub workflow에 추가했고 원격 CI는 실행하지 않았다.
- 테스트 서버의 OpenAI 호환 HTTP 응답을 실제 LangChain 어댑터와 Deep Agents로 처리했다. 합성 요청 7번, 승인 전 파일 0개, 시험 시각 +9초 실행 0건, +11초 로컬 .eml 1개, 민감 문자열 제외를 검사했다. 별도의 로컬 FastMCP에서 읽기 2개와 호출해서는 안 되는 도구를 제공하고 메일·일정 조회만 호출했음을 확인했다. 실제 모델 인증·정확도·지연과 실계정 연결은 미확인이다.
- 기존 검토본과 dc84.jsonl, final254.jsonl, isolated.jsonl을 tests/compare_export.py로 대조했다. 각 25줄·18이벤트·모의 영수증 2건. 비결정적인 ID·시간 등을 제외하고 판정, 근거 수, 초안 해시, 도구, 승인 인자, 결정, 결과, 실행 경로, 제안과 버전 해시가 일치했다. compare.log. final254.jsonl의 SHA-256은 00ac172365ceb7210203964336ae0e3b8e2f4af92c7f48b1da691135a9192418.

### §13 공개 원문과 평가 준비

- collect1.log, forms-final.log. 2026-12-15 19:29:49~19:30:38 KST에 [기업마당](https://www.bizinfo.go.kr/sii/siia/selectSIIA200View.do) 공고 12건, [This Week in Rust](https://this-week-in-rust.org/) 뉴스레터 12건, [ACL Anthology](https://aclanthology.org/2024.acl-long.1/) 논문 초록 13건, [Python 3.12](https://docs.python.org/3.12/library/pathlib.html) 제품 문서 13건을 수집했다. 원본 4,175,611바이트, 추출한 본문 50개가 서로 다르다. public/manifest.jsonl에 개별 URL·UTC 시각·제목·크기·원본 및 본문 해시를 기록했다. 목록 SHA-256은 83cbf22e544bf24a6a3d0f431a103d955aab609bcae945e6fe049f1f243707bb. 원문과 양식은 로컬에만 둔다.
- collection-red.log와 review-red.log에서 누락된 기능을 확인한 후 수집 검증, 양식 버전·응답 완전성, 불일치와 합의·봉인 검사를 구현했다. forms1.log와 forms-final.log에서 A.html과 B.html 각 50건 × 4개 프로필의 미입력 상태를 확인했다. Playwright로 임시 답안 저장·재개·타인 양식 거부를 검증했다. 임시 답안은 폐기했고 실제 평가 답안은 0개다.
- 자료의 대표성, 실제 판단 성능, 개선 효과와 대회 등록은 미확인이다. 남은 입력은 2주 비식별 회의 30건, 실제 활동 기반 집중 20건, 어려운 사례 20건, 개선 신호와 이벤트 20세트(함정 5개 포함), 독립 평가자 2명의 작성과 합의, 별도 28일 실측 자료, 등록 팀명이다. 세부 필드와 절차는 REVIEW.md에 있다. 실제 발송, 일정 쓰기, 평가자에게 전송, 대회 제출, 푸시, 병합, 공개를 하지 않았다.
