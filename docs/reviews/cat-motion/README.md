# MacLounge 고양이

## 캐리커처 재설계

[새 정면·¾ 시안과 왼쪽 눈 비교](./caricature/caricature-review.png)에서 Blender 시안과 Claude·Gemini의 독립 안을 한눈에 볼 수 있습니다. 각도를 바꿔 보려면 [HTML](./caricature/caricature-review.html)을 내려받아 브라우저에서 여세요. [Blender 원본](./caricature/caricature-study.blend)에는 정면과 ¾를 편집할 수 있는 곡선이 있습니다.

이 캐리커처 시안은 정지 디자인 검수 자료입니다. 아래는 앞선 동작 시안입니다.

실제 고양이의 접힌 귀, 한쪽에 치우친 얼굴 무늬, 흰 앞발을 Blender에서 작은 2D 캐릭터로 그렸습니다. Mac에서는 가만히 쉬거나, 기척을 듣고 목표를 보고 나서 한쪽 앞발을 들어 파일 옆을 한 번 짚습니다.

## Mac에서 가리키기

![고양이가 목표를 살피고 한쪽 앞발을 들어 파일 옆을 짚은 다음 거두는 동작](./mac-finder.gif)

![쉼, 기척, 준비, 들기, 뻗기, 접촉, 회수, 쉼 포즈와 35px 및 56px 비교](./pose-sheet.png)

## 휴식

![앞발을 접고 조용히 숨을 쉬다가 눈을 깜빡이는 고양이](./cat-idle.gif)

## 직접 비교

[HTML 검수 페이지](./cat-motion-review.html)에서 **Download raw file**을 눌러 저장한 뒤 브라우저로 여세요. 페이지에서 가리키기 1회 재생, 휴식 루프, 정지, 포즈 선택, 35pt·56pt와 동작 줄이기를 확인할 수 있습니다. 파일 목록은 Finder 배치 모형입니다.

밝은 목록에서 흰 앞발의 방향은 56pt가 더 잘 읽힙니다. 35pt는 작은 크기를 비교하는 기준으로 포함했습니다. 동작 줄이기에서는 정지 접촉 포즈를 표시합니다.

## 제작과 자산

- 긱뉴스의 Codex 펫 사례를 통해 OpenAI `hatch-pet`을 확인하고, 같은 캐릭터 형태와 셀 크기, 첫 휴식 프레임, 투명도 검수 기준을 적용했습니다. [긱뉴스](https://news.hada.io/topic?id=29291) · [OpenAI 검수표](https://github.com/openai/skills/blob/main/skills/.curated/hatch-pet/references/qa-rubric.md)
- 휴식과 접촉을 기준으로 기척, 준비, 앞발이 공중에 뜨는 자세, 회수 자세를 그렸습니다. 준비와 접촉은 잠깐 유지하고 발이 움직이는 구간은 빠르게 넘겼습니다. [GitHub sprite-animation 스킬](https://github.com/ProkStudio/skills/blob/main/skills/game/2d/sprite-animation/SKILL.md) · [Blender Studio Cat Purkour 제작기](https://studio.blender.org/blog/cat-purkour-combining-2d-animation-in-a-3d-environment/)
- [Blender 원본](./maclounge-cat-cels.blend)에 휴식과 가리키기 타임라인 및 편집 가능한 곡선이 있습니다. [투명 WebP 아틀라스](./cat-cels.webp)와 [프레임·시간·접촉 좌표](./cat-cels.json)를 함께 사용합니다. 새 자산은 14셀입니다.

공식 Blender MCP에서 두 장면을 렌더하고 다시 열어 포즈를 확인했습니다. AppKit에서 WebP를 읽고 35pt·56pt의 1x·2x 그리기를 검사했습니다. 이 PR은 캐릭터와 미리보기를 게시합니다. 제품 앱의 라이브 Finder 연결과 서명 빌드 검수는 아직 필요합니다.
