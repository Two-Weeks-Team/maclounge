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
