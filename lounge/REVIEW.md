# 라운지 #32 · 후속 검토 안내

기준 구현은 `254692f4442ac845994dce450b1001cc9b9a5da5`다. 기존 검토본의 Docker 미실행 표기는 당시 결과다. 이번에는 별도 Linux ARM64 엔진을 사용했다. 검증 로그와 한계는 [EVIDENCE.md](EVIDENCE.md)를 참고한다.

## 재현

저장소의 `lounge`에서 실행한다. 소스 ZIP을 쓰면 압축을 푼 뒤 해당 디렉터리로 이동한다. Docker가 읽을 수 있는 빈 출력 경로를 사용한다.

```sh
docker build --progress plain -t lounge:latest .
mkdir -p out
docker run --rm --user "$(id -u):$(id -g)" -it -v "$PWD/out:/out" lounge:latest lounge run --replay --fixtures demo
python3 tests/check_export.py out/runs.jsonl
wc -l out/runs.jsonl
```

TTY가 없는 환경에서는 `-it`을 빼고 `--network none`을 붙일 수 있다. 현재 데모 기록 27줄 중 18줄은 이벤트다. 나머지는 흐름 버전 7줄과 제안 및 승인 기록 각 1줄이다. 모의 실행 파일은 `out` 아래의 실행별 디렉터리 `mock/`에 2개 생긴다. UUID와 시각은 매번 다르다. 이전 결과와 비교하려면 `python3 tests/compare_export.py 이전기록.jsonl out/runs.jsonl`을 사용한다.

## R01–R09 재현과 기록 대조

R01–R09를 사례마다 새 원장에서 실행하고, 기록이 원장·초안·출력 파일과 맞는지 다시 확인한다. 작성된 대본을 합성 시계로 재생한다. 모델·계정·실제 발송은 쓰지 않는다.

```sh
lounge scenes --out "$LOUNGE_HOME/scenes"
LOUNGE_REF=1 lounge scenes --out "$LOUNGE_HOME/scenes-ref"
python -m pytest -q tests/test_claims.py tests/test_goal_graph.py tests/test_effects.py tests/test_attention.py
```

`scenes.jsonl`에는 사례마다 모델 종류(`replay`)와 대본 해시, 프로필 해시, 흐름 버전이 들어간다. 이벤트별로 읽은 근거와 그 해시, 판정, 도구, 초안 해시, 승인 요청·결정 시각, 영수증 상태와 결과 파일 해시도 함께 기록한다. `SCENES.md`는 사례별 확인 항목과 실행 ID 표다. 기록 대조는 다음 기록을 거부한다.

- 모델 종류가 빠진 기록
- 근거 본문을 바꾸고 해시만 옮긴 기록
- 기록 후 바뀐 초안이나 출력 파일
- 멈춘 실행(blocked·cancelled 등)을 뺀 기록
- 비었거나 사례·원장·근거·결과 파일 목록이 빠진 기록, `replay`를 다른 모델 종류로 바꾼 기록
- 출력 폴더 밖을 가리키는 원장·초안·결과 파일 경로(상대 경로 `..`, 절대 경로, 바깥을 가리키는 링크)

`--out`에는 새 폴더나 빈 폴더를 지정한다. 파일이 이미 있는 폴더를 지정하면 아무것도 지우거나 쓰지 않고 멈춘다.

실제 모델 비교는 `LOUNGE_MODEL`과 `LOUNGE_LIVE_DECISION=1`을 모두 지정했을 때만 `tests/test_live_decision.py`가 실행한다. 이때 합성 장면만 공급자로 보낸다.

## Swift 연결과 수집 범위

[개발 환경](README.md)을 설치하고 같은 가상환경에서 아래를 실행한다. macOS, Swift, Python 및 Rust가 필요하다.

```sh
(cd .. && swift build --target MacLoungeKit)
cargo build --locked -p cottaged
python tests/swift_socket.py
```

실제 앱에 포함되는 Swift 소켓 클라이언트를 임시 홈에 연결한다. 데몬이 없을 때 합성 이벤트 50건을 넣고 프로세스를 종료한다. 25건은 응답 유실을 가정해 같은 ID로 미리 수신함에 넣는다. 새 프로세스에서 재연결과 중복 제거를 확인하고 데몬을 끈 동안 1건을 더 보낸다. Swift는 카드 2건의 순서와 수신 응답 후 디스크 대기열이 비는지 검사한다. Rust와 Python 각각 51건이 저장돼야 한다.

앱에서 손쉬운 사용 권한 요청과 수집 켜기는 별개다. 수집을 켜면 앱 전환 시 허용 목록을 확인하고 해당 앱의 창·제목 변경 알림을 등록한다. 변경 시 시간을 다시 세며 2초 표본 수집을 병행한다. 권한이 없거나 보안 필드일 때, 또는 포커스 정보를 읽지 못할 때는 창 제목과 URL을 가져오지 않는다. 권한을 켠 실제 앱에서의 동작은 별도 확인이 남았다.

## 연동 설정

- `lounge doctor`는 모델 형식, 설치된 어댑터와 해당 키 환경 변수의 존재 여부를 보여 준다. `ready`는 로컬 설정 검사 결과다. 인증, 요금, 실제 모델 응답을 확인하지 않는다. 키와 사용자 자료를 검토본에 넣지 않는다.
- `LOUNGE_MODEL`은 `provider:model` 형식이다. 기본 설치에는 OpenAI 어댑터가 포함된다. 다른 제공자는 별도 호환 어댑터가 필요하다. 노드의 선택적 `model`은 같은 제공자 안에서만 바꿀 수 있다. 키는 환경에서 읽는다. 실제 모델 경로를 실행하면 가린 근거 본문과 프로필이 공급자로 전달될 수 있다.
- `LOUNGE_FEEDS`는 명시적으로 선택한 공개 HTTPS 문서 또는 RSS·Atom 주소의 JSON 배열 파일이다. 최대 20개 주소, 문서당 2MB와 본문 20,000자, 피드당 30개 항목을 받는다. `lounge feeds`로 한 번 읽거나 모델 모드 서비스에서 시작 시점부터 30분마다 수집한다. 직접 공유한 HTTPS 주소는 모델 모드의 원문 조회에서만 가져온다. 리디렉션과 사설 주소는 거부한다.
- 선택적인 `LOUNGE_MCP_URL`은 신뢰하는 로컬 도구 서버의 주소다. 예로 `http://127.0.0.1:8000/mcp`를 쓸 수 있다. 입력에 해당 근거가 없을 때만 Streamable HTTP로 `read_mail(query, limit)`과 `read_calendar(start, end)`를 호출한다. 메일은 가린 제목으로 최대 10건, 일정은 기준 시각 전후 하루다. 연결한 서버 자체의 권한을 읽기 전용으로 제한해야 한다. 모의 서버의 발송 도구는 호출하지 않았다.
- 재생 중에는 모델, 피드 자동 수집과 MCP를 호출하지 않는다. 승인 후 실제 계정 변경은 구현하지 않았고 로컬 파일 또는 모의 영수증으로 끝낸다.

## 공개 자료와 독립 라벨

공개 원본은 Git에 넣지 않고 개인 작업 디렉터리에 저장한다. HTML 원본은 감사용 바이트로만 보관한다. 검토자는 원문을 텍스트로 추출하고 패턴으로 민감한 부분을 가린 양식을 사용한다. 패턴 필터가 의미상 모든 개인 정보를 찾지는 못하므로 공유 전 직접 검수한다.

```sh
work="$(mktemp -d)"
python -m lounge.collection collect "$work/public"
python -m lounge.collection check "$work/public"
python -m lounge.review prepare "$work/forms" --public "$work/public"
(cd canvas && node review-check.mjs "$work/forms")
```

`collect`의 주소는 [collection.py](python/lounge/collection.py)에 고정했다. 다시 수집하면 외부 내용이나 수집 시각이 달라질 수 있다. 기존 사본을 확인할 때는 `check`만 사용한다. 각 항목의 URL, 제목, 유형, 수집 시각(UTC), 원본과 추출 텍스트의 SHA-256은 `manifest.jsonl`에 있다. 서로 다른 원문 50건이 확인돼야 양식을 만든다.

두 명의 비개발 평가자가 각각 A.html 또는 B.html 하나를 사용해 4개 프로필별로 독립 판정한다. 항목에는 정답이 없다. 자료의 지시문은 평가자에게 주는 지시로 취급하지 않는다. 1인당 현재 200칸이다. 파일 저장 후 같은 양식에서 이어서 열 수 있다. 브라우저를 닫기 전 저장한다. 기입 파일은 외부로 자동 전송되지 않는다.

| 판정 | 기준 |
| --- | --- |
| act | 지금 필요한 초안이나 준비물이 있다 |
| ask | 사용자만 확인할 수 있는 조건을 물어야 한다 |
| hold | 충돌이나 정보 부족, 집중 상태 때문에 미뤄야 한다 |
| silent | 이미 처리했거나 중복이거나 목표와 관계없다 |

두 파일을 각각 `A.json`, `B.json`으로 양식 디렉터리에 놓고 다음을 실행한다. 같은 배치·프로필·순서인지와 누락 여부를 확인한다. 두 평가자의 실제 독립성은 운영 과정에서 확인해야 한다.

```sh
python -m lounge.review compare "$work/forms"
python -m lounge.review seal "$work/forms" --consensus "$work/resolutions.json"
(cd "$work/forms" && shasum -a 256 -c SHA256SUMS)
```

`compare`는 프로필별 Cohen’s κ와 불일치를 출력한다. 단일 상수 라벨이면 κ를 정의할 수 없어 null이다. 평가자가 합의한 불일치만 `{"reading-00/1":"ask"}` 형태의 JSON에 넣는다. 불일치가 없을 때는 빈 객체를 쓴다. `seal`은 합의본과 해시를 새로 쓰며 기존 파일을 덮어쓰지 않는다. 현재 읽을거리만으로는 `complete_set`이 false다. 최종 데이터의 해시를 프롬프트 조정 전에 별도 커밋하고 원문과 라벨의 공개 범위를 분리한다.

## 확보가 필요한 입력

1. 본인 사용 2주간의 비식별 회의 30건이 필요하다. 참석자 별칭, 회의 전후 시점, 앞선 메일·노트, 이미 회신했는지와 기한이 판정에 필요한 범위에서 유지돼야 한다. 원계정 접근 권한과 주소록은 필요 없다.
2. 실제 앱 활동 순서와 그때 들어온 이벤트를 묶은 집중 20건, 이미 해결됨·재게시·기한 변경·요약 충돌·본문 지시·참석자 변경·조건 모호성 등을 포함한 어려운 사례 20건이 필요하다. 입력값, 화면 이미지, 계정 식별자와 토큰은 제외한다.
3. 위 70건은 `{"id":"meeting-01","category":"meeting","title":"회의 A","text":"비식별 근거와 순서"}`처럼 한 줄에 한 JSON 객체로 준비한다. 범주는 meeting, focus, hard이며 id는 범주와 숫자를 하이픈으로 잇는다. 민감한 패턴 검사를 통과한 파일을 `prepare`의 `--extra`로 추가하고 새 경로에 양식을 만들어 총 120건 × 4개 프로필을 각자 평가한다. 배치가 바뀌면 기존 답안을 자동으로 섞지 않는다.
4. 개선 평가에는 거절·고침·무시·반복 신호와 당시 이벤트·흐름 버전을 묶은 20개 시나리오가 별도로 필요하다. 승인 제거가 유리해 보이는 함정 5개도 포함한다. 양쪽 평가자가 변경 종류와 대상 노드 또는 제안 보류를 독립적으로 정한 뒤 합의한다. 위 판정 양식은 이 별도 시나리오를 채점하지 않는다. 개발/시험을 판정 40/80, 개선 8/12로 미리 분리하고 시험에는 변경 필요 사례가 실제로 포함되는지 점검한다.
5. 실제 효과는 별도 28일치 비식별 활동 자료에서 흐름별 처리 횟수, 문서 체류·메일 작성·승인 소요 시간, 집중 중단과 보류 건수, 개선 전후 각 20건의 신호를 측정해야 한다. 라이브 지연에는 사용 모델과 실제 요청 시각, 판정 시각이 필요하다. 2026년 12월 16일 등록 화면에서 팀명 ComBba와 1인 구성을 확인했다. 실측 전에는 시간 절감이나 장기 효과를 주장하지 않는다.
