# 출시 점검 보고서 시범

ML06.2는 별도로 만든 MacLounge 시험 빌드 하나에서 출시 점검 질문의 답과 근거를 보고서로 남긴다. 보고서는 이 Mac의 원장 폴더에만 저장하고 다시 읽어 확인한다. 카드, iPhone 전송, 네트워크 전송은 없다.

## 순서

1. 개인용 앱과 분리한 시험 빌드를 만든다. 일반 `xcodebuild -scheme MacLoungeMac` 빌드는 쓰지 않는다. 번들 ID `org.maclounge.mac`(project.yml)과 원장 폴더 `~/Library/Application Support/Lounge`(`BridgeClient.home`), 그 안의 `cottaged.sock`, `DurableFile.applicationSupport`의 앱 저장 위치, 켜자마자 iPhone 등록을 읽는 Keychain 서비스 `org.maclounge.mac.usb`(`Apps/Mac/MacLink.swift`), MacFreeSpace가 `~/Library/Application Support`에 직접 만드는 원장 6개를 개인용 앱과 함께 쓰기 때문이다. 앱 잠금(`MacAppLock`, `org.maclounge.mac.lock`)은 일부러 함께 쓴다. 그래서 개인용 앱과 시험 빌드는 동시에 켜지지 않는다. 시험 빌드는 다음처럼 만든다.
   1. 수용된 head를 저장소 밖으로 꺼낸다: `git archive <head> | tar -x -C <시험 원본>`.
   2. 시험 원본에서 아래 줄만 바꾼다. 다른 줄은 바꾸지 않는다. 바꾼 내용을 `diff -ru`로 남기고 SHA-256을 적는다.
      - `project.yml`의 `MacLoungeMac` 대상 `PRODUCT_BUNDLE_IDENTIFIER`: `org.maclounge.mac`과 다른 시험 번들 ID.
      - `Apps/Mac/LoungeBridge/BridgeClient.swift`의 `static let home`: `URL(fileURLWithPath: "<시험 홈>", isDirectory: true)`.
      - `Sources/MacLoungeKit/DurableFile.swift`의 `applicationSupport` 기준 폴더: `<시험 홈>/app-support`.
      - `Apps/Mac/MacLink.swift`의 `RegistrationStore(service: "org.maclounge.mac.usb")`와 같은 이름의 `DispatchQueue` 표지: `<시험 번들 ID>.usb`. 새 서비스는 비어 있어 등록이 없고, 등록이 없으면 USB 교환과 Wi-Fi 탐색을 하지 않는다.
      - `Sources/MacFreeSpace`의 `Simulators.json`, `SpentResultApprovals.json`, `BuildCaches.json`, `SpentCacheApprovals.json`, `SpentCompressionApprovals.json`(`org.maclounge.mac/` 아래)과 `MacLounge/dedup-approvals.json`: 같은 이름으로 `<시험 홈>/app-support/` 아래.
      - `<시험 홈>/cottaged.sock`은 macOS 유닉스 소켓 경로 한도(`sun_path` 104바이트, 끝의 NUL 포함) 안이어야 한다. 103바이트를 넘으면 cottaged가 소켓을 열지 못하므로 더 짧은 시험 홈을 쓴다.
   3. 시험 원본에서 `xcodegen generate` 뒤 `xcodebuild -scheme MacLoungeMac -derivedDataPath <임시 폴더> CODE_SIGNING_ALLOWED=NO ENABLE_DEBUG_DYLIB=NO build`로 만든다. `ENABLE_DEBUG_DYLIB=NO`가 없으면 Debug 빌드의 코드가 `MacLoungeMac.debug.dylib`에 들어가고, 실행 파일만 해시하는 빌드 ID가 코드를 가리키지 않는다.
   4. 같은 시험 원본의 `lounge`에서 `cargo build --locked -p cottaged --target-dir ./target`로 원장 서버를 만든다. 앱은 cottaged를 켜지 않고 `<시험 홈>/cottaged.sock`에 붙기만 한다. `lounge run`은 cottaged와 함께 127.0.0.1:7788 서버도 켜므로 쓰지 않는다.
   5. 실행 전에 서버와 앱을 실행할 전용 셸에서만 `LOUNGE_HOME`을 시험 홈의 절대 경로로 지정한다. 다음 변수를 모두 해제한다. 다른 실행기나 기존 셸의 설정을 상속하지 않는다.

      ```sh
      export LOUNGE_HOME="<시험 홈>"
      unset MACLOUNGE_JOB_LEDGER MACLOUNGE_SIMULATOR_LEDGER MACLOUNGE_CACHE_LEDGER
      unset MACLOUNGE_CACHE_APPROVALS MACLOUNGE_RESULT_APPROVALS MACLOUNGE_COMPRESS_APPROVALS MACLOUNGE_DEDUP_APPROVALS
      ```

      실행하지 않는 사람이 따로 확인한다. 두 프로세스에 전달될 환경에서 위 일곱 경로가 해제됐고 기본 경로가 시험 홈 안으로 바뀌었는지 확인한다. `Info.plist`의 `CFBundleIdentifier`가 시험 번들 ID인지, 실행 파일에 `<시험 홈>` 경로가 들어 있는지(`grep -c`), 위에서 바꾼 공유 위치 이름(`org.maclounge.mac/`, `org.maclounge.mac.usb`, `MacLounge/dedup-approvals.json`)이 `<시험 홈>` 밖으로 하나도 남지 않았는지(앱 잠금 이름만 예외), `Contents/MacOS`의 Mach-O가 실행 파일 하나뿐인지, 개인용 앱(`org.maclounge.mac`, `org.maclounge.mac.qa`)이 꺼져 있는지, `<시험 홈>`이 소유자 전용(0700)이고 개인 Lounge 폴더가 아닌지 본다. 하나라도 다르면 실행하지 않는다.
   6. 같은 시험 원본의 `lounge`에서 방금 빌드한 `./target/debug/cottaged "<시험 홈>"`을 먼저 켠다. PATH에서 찾은 서버는 쓰지 않는다. 시험 빌드도 아래와 같이 격리한 환경에서 실행 파일을 직접 켠다. 시험 중에는 iPhone 케이블을 빼 둔다. 앱은 1초마다 usbmuxd의 기기 목록을 읽는다. 켠 동안 앱과 cottaged의 pid 둘 다에 대해 `lsof -p <pid>`를 몇 초 간격으로 여러 번 보고, 열린 원장·소켓이 모두 `<시험 홈>` 아래이며 개인 폴더는 하나도 열리지 않았는지 확인한다. 경로는 공백에서 자르지 않고, 대소문자만 다른 경로도 같은 폴더로 본다. 하나라도 다르면 멈추고 보고서를 만들지 않는다.
   7. 끝나면 시험 빌드를 종료하고 cottaged를 멈춘 뒤, 두 프로세스가 남지 않았고 `<시험 홈>` 아래 파일을 잡은 프로세스가 없는지 확인한다.
2. `lounge.team_report.build_id(<app 경로>)`로 빌드 ID를 고정한다. 번들 ID, 버전과 빌드 번호, 실행 파일의 SHA-256으로 만든다. 이전 빌드나 QA 빌드의 ID로 대신하지 않는다.
3. 조사자와 검수자가 같은 빌드에서 같은 질문에 각자 답한다. 답마다 역할, 사람, 빌드 ID, 질문, 답, 근거 목록, `mock: false`를 적는다. 조사자는 AI 세션이 맡을 수 있고 그때는 AI라고 적는다. 검수자는 사람이다.
4. 같은 사례·같은 작업의 team.v1 영수증을 받는다. 영수증은 그 사례의 `status` 요청과 그에 대한 응답 한 쌍이다. `prepare`나 다른 요청의 응답은 영수증이 아니다.
   1. 실행은 기존의 신뢰된 부모를 거친다. `TeamBridge(program, sha256, workspace, parent).request(<status 요청>)`이고, `parent()`가 돌려주는 프레임이 AgentCottage로 그대로 간다.
   2. 판독은 AgentCottage가 정한 관찰자만 한다. 그 프레임의 `observer`에 별도로 임명된 관찰자 세션을 적는다. 관찰자는 실행자와 다른 사람이고, 결정한 세션과 다른 세션이며, 같은 기기·physical_id에서 관찰자 역할이 유효해야 한다(AgentCottage `src/team_bridge.rs`의 `Observer`). 관찰자 프레임은 확인 증명 없이 `status` 요청에만 붙는다.
   3. 판독 뒤 같은 작업의 `status`를 다시 요청한다. 응답이 `verified`이고 `effect.observer`가 실행자가 아니어야 한다. 이 요청과 응답을 각각 그대로 소유자 전용 파일로 남긴다.
   4. 임명된 관찰자, 실제 판독, 실제 응답이 없으면 만들어 넣지 않는다. 그 경우 보고서는 `readback` 또는 `receipt` 이유로 `incomplete`에 그친다.
5. `report(c, case_id, app=..., build=..., answers=..., reply=<status 응답>, envelope=<status 요청>)`가 `<시험 홈>/reports/case.<사례 ID의 SHA-256>/report.json`에 소유자만 읽을 수 있게 저장한다. `LOUNGE_HOME`은 `<시험 홈>`이다. `cottage.core.open()`의 기본 원장 이름은 `<시험 홈>/lounge.db`이며 보고서 기준은 `Core.home`인 `<시험 홈>`이다. 실제 DB 파일은 `<시험 홈>/v2/lounge.db`에 있다. 사례 ID의 대소문자를 그대로 해시하므로 대소문자를 구분하지 않는 디스크에서도 파일을 구별한다. 원장에는 형식·내용의 SHA-256·상태·시각을 기록한다. `read(c, case_id)`는 이전 형식일 때만 기존 `reports/<case_id>/report.json`을 읽는다. 해시·사례·상태가 다르면 조회되지 않는다. 최초 저장 확인이 실패하면 `saved` 사유로 미완료 상태를 다시 저장한다. 쓰기 자체가 실패하면 저장을 보장할 수 없으므로 원래 오류를 확인한다. `case_id`는 team.v1 식별자 규칙(영문자·숫자·`_`·`-` 1–128자, 첫 글자는 영문자나 숫자, AgentCottage `team_wire::identifier`)을 따라야 한다. 같은 규칙이 영수증 요청의 작업 ID·실행자 ID와 판독 관찰자에도 적용된다. 사례 ID가 잘못된 경우에만 `report`는 저장 전에 `ValueError`를 내며 `read`는 아무것도 돌려주지 않는다. 사례 ID가 유효하면 잘못된 작업 ID·실행자 ID는 `receipt`와 `readback`, 잘못된 관찰자 ID는 `readback`을 사유로 `incomplete` 보고서를 남긴다. UTF-8 JSON에 보존할 수 없는 답은 `answer` 사유로 기록하고 해당 답과 결과는 비워 둔다. `false`와 `0`은 유효한 답이다.

## 판정

`verified`는 아래 조건을 모두 충족한 경우다. 하나라도 빠지면 `incomplete`이고 `reasons`에 이유를 모두 적는다.

| 조건 | 빠졌을 때 이유 |
| --- | --- |
| 영수증의 사례와 보고서 사례가 같다 | `case` |
| 영수증 요청이 team.v1 스키마의 `status`이고 등록된 대상 `schedule.md`와 올바른 작업 ID·실행자 ID를 가진다. `prepare`, 다른 스키마, 대상 누락·미등록 대상, 객체가 아닌 요청은 영수증이 아니며 판독도 인정하지 않는다 | `receipt`, `readback` |
| 디스크의 앱과 두 답이 같은 빌드 ID다 | `other_build` |
| 조사자와 검수자가 서로 다른 사람으로 하나씩 답했다. 역할과 사람이 비어 있지 않다. 공백·전각·대소문자만 다른 이름은 같은 사람이다 | `roles` |
| 두 답이 모두 실제 응답이다 | `mock` |
| 두 답이 비어 있지 않은 같은 질문에 답했다 | `question` |
| 두 답 모두 답이 있다(없음, 빈 문자열, 빈 배열·객체는 결측. `false`와 `0`은 답이다) | `answer` |
| 두 답이 같다(질문 결측과 겹쳐도 따로 판정하며, 이때 어느 답도 결과로 남기지 않는다) | `disagreement` |
| 답마다 근거 목록이 있고 항목이 모두 비어 있지 않은 문자열이다 | `evidence` |
| 영수증이 같은 작업의 `verified`이고 독립 판독이 있다. 실행자(`actor_id`)와 관찰자가 모두 team.v1 식별자 규칙을 따라야 하며, 공백·없음·숫자·공백 포함 ID나 관찰자가 실행자와 표기만 다른 경우는 판독이 아니다. 다른 작업의 시작, 객체가 아닌 응답도 판독이 아니다 | `readback` |
| 저장한 파일을 다시 읽어 같은 내용이다 | `saved` |

## 근거 범위

`lounge/tests/test_team_report.py`의 `test_team_report`는 실제 앱과 같은 구조의 합성 번들로 판정 규칙을 검사한다. `test_missing_or_blank_parts_are_incomplete`는 질문·답·역할·사람이 없거나 근거가 빈 경우가 저장과 재조회 모두에서 `incomplete`인지 확인한다. `test_blank_observers_people_and_empty_answers_are_not_verified`는 공백 관찰자, 같은 사람의 다른 표기, 빈 답을 같은 경로로 확인하고 `false`·`0` 답은 `verified`로 남는지 본다. `test_only_the_case_status_readback_verifies`는 `prepare`·다른 스키마·대상 누락과 미등록 대상·다른 작업·잘못된 응답이 저장과 재조회 모두에서 `incomplete`이고 같은 사례의 `status` 판독만 `verified`인지 본다. `test_case_ids_follow_the_team_contract_before_saving_or_reading`은 규칙에 맞지 않는 사례 ID가 원장 폴더 안팎에 아무것도 쓰지 않는지 본다. `test_actor_and_observer_follow_the_team_identifier_rule`은 규칙 밖 실행자·관찰자 ID가 저장과 재조회 모두에서 `incomplete`이고 128자 경계는 `verified`인지 본다. 모든 시험의 영수증 요청은 고정 자료의 `status` 요청이다. 1번의 시험 빌드 절차와 4번의 관찰자 판독은 아직 실제로 실행하지 않았다. 실제 빌드에서는 빌드 ID 계산만 확인했다. 실제 조사자·검수자 응답과 실기기 영수증으로 만든 보고서는 아직 없으며, 합성 시험 통과로 대신하지 않는다.
