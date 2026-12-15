# 내 구독과 에이전트를 라운지 대화방에 연결하는 방법

2026년 12월 15일 KST 공개 문서 기준. 개인 계정, 사용 잔량, 제휴 자격, 실제 왕복은 확인하지 않았다. 아래는 연결 후보와 검증 절차다. **처음에는 Mac이 연결을 관리하고 iPhone은 방에서 요청·검토·중지한다.** 첫 버전은 한 사람이 보유한 여러 계정과 그 사용량을 분리한다. 다른 사람과의 공동 작업방은 후속 범위다.

**출시 적용 순서** · [세 앱의 역할과 연결 기준](../superpowers/specs/2026-12-15-lounge-team.md)을 따른다. 기본 ChatGPT → 리더 Claude → 지속 관리 Muse만 첫 출시 대상이다. 아래의 다른 제품은 이후 한 종류씩 검토할 후보이며 동일 계열 제품을 대신 연결하지 않는다.

## 사용자가 보게 될 차이

| 방에서 고른 이름 | 어떤 일이 일어나는가 | 이용 가능하다고 표시할 조건 |
|---|---|---|
| 직접 연결 · Codex, Antigravity | Mac에서 공식 클라이언트로 명시적인 요청을 보낸다. | 인증된 본인 세션에서 합성 질문과 답변을 같은 스레드에 연결하고 취소·재연결을 확인했다. |
| 구독 모델 · 라운지 | 라운지가 자체 지시문과 도구를 써서 허용된 모델에 요청한다. | 대상 앱의 배포 조건, 모델 사용 범위, 비용에 동의했고 추론이 실제 완료됐다. 모델 이름과 비용 출처를 표시한다. |
| 초대 · dots, Muse, Duet, Pickle | 외부 에이전트가 사용자의 지시에 따라 방의 제한된 도구나 게스트 페이지에 접근한다. | 이벤트, 예약 조회, 수동 호출을 구별한다. 발신자·작업·권한 범위가 검증된 답변이 돌아와야 왕복 성공이다. |
| 직접 전달 | 사용자가 검토한 요청을 복사하거나 해당 앱으로 공유한 뒤 결과를 가져온다. | 대상 앱이 실제로 받는 공유 형식만 제공한다. 가져온 글은 ‘사용자 전달’로 표시한다. |

**같은 회사 이름으로 대체하지 않는다.** 예를 들어 @dots가 응답하지 않으면 그 요청은 대기 또는 만료된다. 대신 Codex나 API 모델이 작성한 답에 dots 이름을 붙이지 않는다.

## 공급자별 허용 경로와 과금 경계

### OpenAI

- **Codex 본인 세션** · [Codex 인증](https://developers.openai.com/codex/auth)에는 ChatGPT 로그인과 API 계정 과금 방식이 있다. Mac의 [App Server](https://developers.openai.com/codex/app-server)를 표준 입출력으로 연결해 초기화와 스레드별 턴을 구분한다. CLI의 기존 로그인만으로 배포 앱에 사용자 구독을 양도받았다고 판단하지 않는다.
- **라운지 자체 추론** · [Sign in with ChatGPT 안내](https://developers.openai.com/siwc/quickstart)와 [로컬 및 오픈소스 안내](https://developers.openai.com/siwc/token-sharing-open-source)에 따르면 적격 Plus·Pro 이용자가 별도로 동의한 Responses API 요청에 기존 플랜 또는 이용 가능한 크레딧을 쓸 수 있다. 신원 로그인만으로 추론·대화 내역·dots 세션에 접근할 수 없다. 개인 로컬 프로젝트는 [공식 예시](https://developers.openai.com/cookbook/articles/sign-in-with-chatgpt)를 따르고, 유료 또는 원격 호스팅 제품은 별도 신청·자격을 확인한다. [App Server용 안내](https://developers.openai.com/siwc/token-sharing-open-source/codex-app-server)에 따라 모델 목록과 실제 사용 가능 여부를 구별한다.
- **실제 dots 참여** · [MCP Events](https://developers.openai.com/plugins/build/mcp-events)는 적격 클라우드 대화와 dots를 지원한다. 사용자가 특정 방의 멘션에만 반응하도록 지시하면 ChatGPT가 구독한다. 검증된 콜백에 서명한 이벤트를 보내고, 따로 허용한 읽기·응답 도구를 호출할 때만 결과가 돌아온다. [사용자 정의 MCP 서버 안내](https://developers.openai.com/api/docs/guides/custom-mcp-server)와 [dots의 백그라운드 제한](https://openai.com/security-and-privacy/dots-privacy/)에 따라 조직 설정·쓰기에 대한 확인·자발적 조사 제한을 존중한다. 단순 조회 연결, 이벤트 전달 성공, 답변 등록을 각각 기록한다.

### Anthropic

- **Claude Code** · [제공 조건](https://code.claude.com/docs/en/legal-and-compliance)을 적용한다. 제품에서 실행할 경우 별도 계약이 없다면 상업 약관을 적용하고 공식 바이너리와 내장 인증 방식을 유지하며 최종 사용자가 직접 로그인한다. 사용자의 구독 자격 증명을 라운지가 수집해 대신 호출하거나 중계·재판매하지 않는다. [Channels](https://code.claude.com/docs/en/channels)는 실행 중인 세션과 승인된 플러그인, 조직에 따라 관리자의 활성화가 필요한 연구 프리뷰다. 라운지 자체 채널이 허용됐다고 가정하지 않는다. 프로젝트별 기존 Claude 세션을 존중하고 사용자 입력 중에는 요청을 보류한다.
- **라운지의 Claude Agent SDK** · 제품 통합에는 [Claude API 또는 지원 클라우드 경로](https://code.claude.com/docs/en/legal-and-compliance)를 사용한다. 적격 Max·Ultra·Team이 [별도로 청구해 연결한 API 크레딧](https://platform.claude.com/docs/en/about-claude/api-credits-for-subscribers)은 Agent SDK 등에 적용할 수 있다. 일반 Claude Code 사용 한도와 별도다. 기업의 [Claude Platform OAuth 연결 과금](https://platform.claude.com/docs/en/manage-claude/oauth-apps/overview)은 자격 조건이 있는 베타다.
- **Claude Duet** · [Duet 안내](https://support.claude.com/en/articles/17631495-get-started-with-claude-duet)는 계정의 커넥터와 자체 브라우저를 설명한다. [Claude 원격 MCP](https://support.claude.com/en/articles/11175166-get-started-with-custom-connectors-using-remote-mcp)의 도구가 해당 Duet 계정에서 실제로 호출되는지 확인한다. 임의의 방 멘션이 Duet을 즉시 깨운다는 보장은 확인하지 못했다.

### Google

- [Gemini CLI의 개인 계정 전환 공지](https://github.com/google-gemini/gemini-cli/discussions/28017)에 따라 개인용 기본 후보는 **Antigravity CLI**다. [공식 FAQ](https://antigravity.google/docs/faq/)는 원형 실행기를 지원 인터페이스로 쓰는 UI·도구·하위 에이전트를 허용한다. [agy acp](https://antigravity.google/docs/cli/acp/)는 표준 입출력 JSON-RPC를 쓴다. Antigravity 토큰을 외부에서 사용하거나 개인 한도를 모으거나 CLI를 원시 모델 프록시로 사용하지 않는다.
- [인증 안내](https://antigravity.google/docs/install/?tab=cli)와 [요금제](https://antigravity.google/pricing/)에서 개인 무료·Pro·Ultra와 SDK의 API 키·클라우드·로컬 모델 경로를 구분한다. Ultra의 제휴 앱 추론 프로그램에 라운지가 포함됐는지는 미확인이다. 유료 초과량과 API 과금으로 자동 전환하지 않는다.

### Meta Muse와 Pickle

- **Muse** · [Meta Connector Platform](https://platform.muse.ai/docs)에 라운지의 방 읽기·결과 등록 기능을 한정해 제출하는 방안과 [Poppy 1.0](https://muse.ai/blog/poppy-personal-agent-protocol)을 통해 Muse가 라운지의 웹 서비스나 도구를 발견하는 방안을 검증한다. 두 경로 모두 Muse가 라운지에 접근하는 방향이다. 라운지가 개인 Muse 계정에 직접 메시지를 넣거나 대화 이력을 읽는 공개 권한은 확인하지 못했다.
- **Pickle.com** · [작업 위임](https://www.pickle.com/help/tasks/delegate), [예약 작업](https://www.pickle.com/help/tasks/scheduled), [이용 한도](https://www.pickle.com/help/credits/usage-credits)와 [이용약관](https://www.pickle.com/terms-of-service)을 기준으로 사용자가 Pickle에서 게스트 페이지를 열고 선택한 업무를 확인하는 경로를 시험한다. 예약 실행에는 한도가 소모될 수 있다. 직접 호출 API나 즉시 푸시 수신은 미확인이다. [Picky의 Pickle](https://picky.day/docs/manual/operating-mac-apps/)은 별개 제품으로 등록한다.

## 연결을 출시하기 전에 확인할 것

1. **첫 사용** · ‘기존 구독 사용’, ‘별도 API 계정’, ‘앱으로 직접 전달’을 고른다. 계정·워크스페이스·플랜·전송 대상·예상 비용 범위를 먼저 보여 준다. 추가 결제는 기본 금지한다. 비용 상한을 강제할 수 없으면 무인 유료 작업은 멈춘다. 한도 도달은 같은 계정에서 기다리거나 직접 전달한다.
2. **최소 공개** · iPhone과 채팅에는 공급자 인증 토큰을 보내지 않는다. Mac에서 로컬 연결만 켜면 클라우드 에이전트가 사설 주소에 접속할 수 있다고 가정하지 않는다. 외부 접속을 별도로 활성화할 때만 HTTPS 게스트 서비스에 선택한 요청과 허용된 근거를 제공한다. 원본 대화 전체와 Mac 제어권은 열지 않는다.
3. **참가자 검증** · 방·발신자·작업별로 제한한 초대, 만료, 취소, 접근 내역과 회신 출처를 기록한다. 게스트 링크 소지 사실만 확인한 경우 ‘초대 링크 응답’으로 표시한다. 공급자 측 신원 증명이 없으면 공식 계정 인증 표시를 생략한다.
4. **왕복 시험** · 맥과 아이폰에서 같은 멘션을 재전송해 중복 답변·중복 과금 요청을 막는지 확인한다. 다른 방 접근, 취소 후 늦은 회신, 무응답, 연결 해제, 기기 잠금과 네트워크 재연결을 포함한다. 방 참가자는 자료와 제안을 올릴 수 있고 사용자 명의 승인·발송·구매는 할 수 없다. 외부 에이전트 자체 계정의 별도 권한까지 라운지가 통제한다고 약속하지 않는다.
5. **증거** · 공급자 공식 문서 URL과 확인일, 앱 버전·배포 유형·플랜 유형, 동의 범위, 익명화한 요청/응답 ID, 쓴 크레딧, 결과·실패 사유만 보존한다. 사용자 계정으로 왕복하기 전에는 모두 ‘설계 후보’다.
