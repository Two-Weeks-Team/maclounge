# #32 검증 기록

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
