# 라운지 #32 · 이전 해커톤과 이번 대회 공개작 비교

2026년 12월 15일 KST 공개 자료 기준. **조용히 기다리는 기능도, 거절을 배워 다음 판단을 바꾸는 기능도 이미 다른 팀이 소개했다.** 라운지의 승부처는 사용자가 규칙을 바꾸기 전에 어떤 후속 메일이 사라지고 어떤 중요한 약속이 남는지 검토하고, 잘못된 변경은 되돌릴 수 있다는 점이다. 아래 비교에서 도출한 제안이며 독점 기능이나 수상 예측으로 해석할 수 없다.

## 비교 기준

[국내 공식 공고](https://aifactory.space/ko/competitions/9326)와 [행사 안내](https://luma.com/qh5j0yhv)에서 주최와 심사 대상을 확인했다. AIFactory와 LangChain KR의 같은 대회 직전 회차를 특정하는 주최 측 수상 목록은 공개 검색에서 확인하지 못했다. [공식 참고 사례 타이리](https://aifactory.page/community?event=langchain-personal-agent-hackathon-26h2)는 새 판단이 필요할 때만 개입하는 운영 사례다. 전회 수상 이력으로 집계하지 않았다.

아래에서는 발표 주체가 밝힌 순위와 제작자가 밝힌 기능을 구분했다. 타 팀의 코드를 실행하거나 영상·지표를 독립적으로 재현하지 않았다. 과거 대회에는 주제와 배점의 차이가 있어, 각 사례에서 얻을 수 있는 것은 시연 아이디어까지다.

## 먼저 열린 인접 대회

| 대회와 확인 수준 | 제작자 또는 주최 측이 설명한 장면 | 라운지에서 시험할 것 |
| --- | --- | --- |
| [LangChain 커뮤니티 × SurrealDB 런던 공식 1위](https://www.linkedin.com/posts/langchain-oss_over-this-past-weekend-the-london-langchain-activity-7437900444141735936-kKdB) | [Taro 제작자 설명](https://www.linkedin.com/posts/jtranuk_so-much-fun-so-much-learned-thanks-langchain-activity-7440469029477220352-6KZv)에서 주문·리뷰·대화와 개인 문맥을 함께 조회해 쇼핑 질문을 푼다. | 캘린더, 정정 메일, 기존 답장 중 무엇이 초안의 어느 구절을 바꿨는지 짝지어 제시한다. |
| [같은 런던 대회 공식 3위](https://www.linkedin.com/posts/langchain-oss_over-this-past-weekend-the-london-langchain-activity-7437900444141735936-kKdB) | [Dead Reckoning 제작자 설명](https://www.linkedin.com/posts/activity-7436763576402546689-fu-P)에서 코드 버전 차이나 누락을 찾아 수정안과 GitHub 이슈로 연결한다. | 변경 전후의 차이를 최종 결과물에서 읽을 수 있게 한다. 외부 행동은 이번 대회 승인 원칙을 적용한다. |
| [LangChain × Fireworks AI × Factory 공식 발표](https://www.linkedin.com/posts/langchain_huge-thank-you-to-everyone-who-participated-activity-7229550599363518464-08CP) | 1위 Legislative Guru는 법안이 생활에 줄 영향을 풀어 주고 3위 LazyPMs Inc는 PM의 릴리스 노트 작성을 자동화한다. | 회의 뒤 누가 누구에게 무슨 후속 조치를 알려야 하는지, 완성된 초안으로 보여 준다. |
| [샌프란시스코 Deep Agents Hack 주최 측 발표](https://www.linkedin.com/posts/tokensand_250-builders-50-projects-one-day-to-build-activity-7444775583575756800-CaHl) | 2위 Lumera Energy는 전력 상황과 사용자의 수동 변경을 다음 판단에 반영한다. 3위 DeepOps는 장애 감지 후 해결안을 준비하고 위험한 변경은 승인을 받는다. | 사용자의 거절 이전과 이후에 같은 종류의 회의를 넣고, 예외적으로 필요한 중요한 후속 조치가 보존되는지 확인한다. |
| [국내 2025 새싹 해커톤 출품자 저장소](https://github.com/codingdarin/seoul-jipsa-ai) | 팀 수상한디의 서울 집사 프로젝트는 계약 조건과 입지 등 여러 분석을 종합해 주거 선택에 관한 구체적 조언을 예시로 든다. 출품자 표기만 확인했다. | 최종 사용자가 바로 판단할 수 있는 한 장의 결과를 먼저 보인다. |

## 이번 대회 공개 프로젝트 11건

[GitHub 공개 저장소 검색](https://github.com/search?q=%22LangChain+Personal+Agent+Hackathon%22+in%3Areadme+created%3A2026-12-01..2026-12-15+is%3Apublic&type=repositories)에서 12월 1~15일 생성되고 README에 영문 대회명이 들어간 공개 저장소 37개가 조회됐다. 포트폴리오 등도 섞인 검색 결과다. 이 중 대회명과 제품 설명이 있으며 비교에 유용한 11건의 README를 GitHub API로 읽었다. 각 링크는 12월 15일 20시 17분 KST까지의 기본 브랜치 커밋을 가리킨다. 선정 표본이므로 관심 주제별 점유율을 추정할 수 없고, 접수 완료·본심 진출·제품 성능도 확인되지 않았다.

| 공개 프로젝트 | README가 설명하는 핵심 | 라운지에 주는 질문 |
| --- | --- | --- |
| [챙김](https://github.com/yeunsu0918/quiet-agent/blob/22aa0d45a80322a9ee803329226096b12501c94d/README.md) | 메일·일정 변화에서 중복과 기처리를 거르고 키 없이 11개 판정을 재현한다. | 같은 메일의 재수신과 **기한 한 줄이 정정된 메일**을 구별하는가? |
| [틈](https://github.com/jackhyunwoo/tieum/blob/92f5ad0d59444346efb9d5fc718a538b2099dcda/README.md) | 미리 정한 일정 과제 8개에서 항상 알릴 때 8건, 개인 정책 적용 후 3건에 개입했다고 보고한다. | 알림 감소와 함께 놓친 중요 건수를 공개하는가? |
| [미리](https://github.com/yhs0719yhs/miri-personal-agent/blob/808904fa3b670e1476377c336b13305dea739970/README.md) | 거절 사유를 규칙으로 저장하고 다음 공고를 거르거나 대안을 제시한다. | 한 번의 거절을 과잉 일반화할 위험과 반복 거절의 차이를 설명할 수 있는가? |
| [flow-sentinel](https://github.com/jo-seungho/flow-sentinel/blob/c91aa15cd992caa868015e9fc2aa95f38a66c6be7f85899aff746b67c3bd08c8/README.md) | 사장이 승인한 계획을 실행하며 거절·취소 이력을 새 규칙으로 반영할지 묻는다. | 규칙을 승인하기 전에 과거 사례별 영향과 예외를 확인하고 복원할 수 있는가? |
| [모이미](https://github.com/novoodi/moimi-personal-agent/blob/d3eed6e0312705e429ad90cee8d0fb7e5e3378c5/README.md) | 기존 Android 모임 비서에 기기 내 정보 보호와 Deep Agents를 결합한다고 소개한다. | 기존 Mac 앱과 이번에 구현한 판단·통제의 경계를 즉시 확인할 수 있는가? |
| [Quiet Desk](https://github.com/aoi562227/quietdesk/blob/32ae2a3cc41baab336cc160b5b77b56cee99ff5a/README.md) | 반복 결제 변동의 연간 영향과 보낼 문장을 제시하고 실행 기록 콘솔을 제공한다. | 초안과 그 판단 근거를 한 화면에서 볼 수 있는가? |
| [마감지기](https://github.com/jso6999/deadline-keeper/blob/19395ba7715c7f6fb06a6a8ac3ebaba2e9a33495/README.md) | 예제 이벤트 8건, 한국어 내레이션과 자막을 넣은 실행 기록 재생 영상을 소개한다. | 영상의 핵심 행동마다 바로 찾을 수 있는 실행 ID와 일치하는 결과가 있는가? |
| [다음수](https://github.com/gongback-lab/next-move/blob/ae6d36ef5a48f2fd70848a40911863f43655dc92/README.md) | 자격·중복·처리 시점을 따져 초안과 일정을 만들고 오프라인 재현 경로를 구분한다. | 무키 재생과 실제 모델의 독립 판단을 구분했는가? |
| [공고레이더](https://github.com/iamhuman-cheolheelee/oppo-radar/blob/66c1f71e674c52e058c9f6f842aacc4e56b45b87/README.md) | 자격·가용 시간·이력을 바탕으로 공고를 추려 착수 카드와 마감 일정 초안을 묶는다. | 사용자의 제약 한 가지가 바뀌면 초안의 어느 부분이 바뀌는가? |
| [취준 파이프라인 비서](https://github.com/langchain-hackathon-team/career-pipeline-agent/blob/a5da7cc330705aab695f7794c4d878ceb0e453bf/README.md) | 구직 목표일에서 역산해 지금 필요한 지원 초안만 승인 요청한다. | 왜 오늘 이 회의 직후에 개입해야 하는가? |
| [아이랑](https://github.com/dlwnsgus777/airang/blob/bf1964ebdd5ed3201ad84d86acf5f182aa6f2889/README.md) | 자녀가 있는 부모의 나들이에 앞서 혼잡도를 다시 보고 거절과 요청을 다음 추천에 반영한다. | 초안 승인 직전 새 답장이나 정정이 들어오면 오래된 초안을 중단하는가? |

## 출품 전략으로 옮기기

1. **기준선**으로 모든 회의에 늘 초안을 만드는 방식과 기존 라운지 정책을 놓고, 새 제안까지 같은 사건 집합에 적용한다. 세 경우의 불필요한 카드 수, 놓친 중요한 약속 수, 바로 쓸 수 있는 초안 수를 분모와 함께 표로 낸다. 자료가 합성이면 화면에서도 명시한다.
2. **반례**로 같은 제목·다른 날짜, 이미 보낸 답장, 중복 전달, 기한만 바뀐 정정, 예외적으로 외부 후속이 필요한 사내 회의를 넣는다. 바뀐 사실 하나와 최종 행동이 연결돼야 한다. 단순히 알림이 줄었다는 이유로 성공으로 세지 않는다.
3. **차별화 장면**은 반복 거절 뒤 바뀔 과거 사례와 그대로 남을 중요 사례를 함께 확인하고, 사용자가 적용·복원했을 때 다음 회의가 달라지는 모습이다. 검증 전에는 계획으로만 표기한다. 실제 발송 없이도 [공식 요건](https://aifactory.space/ko/competitions/9326)에 맞는 근거 첨부 회신 초안을 보여 줄 수 있다.
