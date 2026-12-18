// Run only on the synthetic demo and evaluation directories from the README.
import { chromium } from "playwright";
import {
  readFileSync as read,
  writeFileSync as write,
  mkdirSync,
} from "node:fs";
import { resolve } from "node:path";
import { execFileSync } from "node:child_process";
const [input, evaluation, output, rev] = process.argv.slice(2);
mkdirSync(output + "/pdf", { recursive: true });
mkdirSync(output + "/frames", { recursive: true });
const rows = read(input + "/runs.jsonl", "utf8")
  .trim()
  .split("\n")
  .map((v) => JSON.parse(v));
const events = rows.filter((r) => r.event);
const meeting = events.find(
  (t) => t.event.kind === "calendar.ended" && t.receipts.length,
);
const brief = events.find((t) => t.event.kind === "calendar.upcoming");
const prop = rows.find((r) => r.graph_proposals).graph_proposals;
const req = meeting.approval_requests[0],
  receipt = meeting.receipts[0];
const rejected = events.filter((t) =>
  t.approval_decisions.some((d) => d.type === "reject"),
);
const metrics = JSON.parse(read(evaluation + "/metrics.json", "utf8"));
if (
  !receipt.result.mock ||
  req.args.to !== "min@example.invalid" ||
  metrics.mode !== "synthetic-scripted-replay" ||
  !rev.match(/^[0-9a-f]{7,40}$/)
)
  throw Error("synthetic export only");
const esc = (t) =>
  String(t)
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;");
const shot = (n) =>
  '<img src="data:image/png;base64,' +
  read("test-results/" + n + ".png").toString("base64") +
  '">';
const line = (k, v) =>
  '<div class="line"><strong>' +
  esc(k) +
  "</strong><span>" +
  esc(v) +
  "</span></div>";
const panel = (name, text) =>
  '<article><div class="eyebrow">' + esc(name) + "</div>" + text + "</article>";
const num = (n, s) => '<div class="stat"><big>' + n + "</big>" + s + "</div>";
const hero = (name, sub) => "<h1>" + name + "</h1><p>" + sub + "</p>";
const grid = (...items) => '<div class="grid">' + items.join("") + "</div>";
const page = (chapter, body) => ({ chapter, body });
const guideOnly = process.argv.includes("--guide-only");
const score = ({ accuracy }) =>
  accuracy == null ? "미측정" : (100 * accuracy).toFixed(1) + "%";
const pages = [
  page(
    "01   /   LOUNGE",
    '<div class="cover"><h1>MacLounge</h1><h2>회의가 끝나면 초안을 준비하고,<br>집중할 때는 급한 일만 알립니다.</h2><p>맥에서 혼자 일하는 사람을 위한 로컬 에이전트</p></div><aside>ComBba　·　개인 1인　·　내부 검토본</aside>',
  ),
  page(
    "02   /   사용자",
    hero(
      "혼자 일하는 날, 회의 하나가 남기는 일",
      "AI 제품을 개발하는 1인 창업자는 오전에 지원 공고를 살피고 오후에 시안을 검토합니다. 그 사이에도 답장과 일정 확인이 이어집니다.",
    ) +
      grid(
        panel(
          "회의 전",
          "<h3>무엇을 결정하기로 했지?</h3>메일과 지난 노트를 오가며 약속을 다시 찾습니다.",
        ),
        panel(
          "회의 후",
          "<h3>누구에게 무엇을 보내지?</h3>외부 미팅에는 회신이 필요하지만, 사내 일대일 회의는 메모면 충분합니다.",
        ),
      ),
  ),
  page(
    "03   /   사용 전후",
    hero(
      "같은 하루에 달라지는 세 가지",
      "합성 이벤트를 같은 흐름 엔진으로 처리했습니다.",
    ) +
      line(
        "문서를 읽을 때",
        "공고를 다시 찾던 일 → 120초 머문 문서에서 제출물과 기한을 한 장으로 확인합니다.",
      ) +
      line(
        "회의 앞뒤",
        "메일 검색과 회신 작성 → 30분 전 브리프를 읽고, 종료 후 초안을 검토합니다.",
      ) +
      line(
        "집중할 때",
        "도착할 때마다 열던 자료 → 급하지 않은 항목은 보류하고 18시 보고에서 확인합니다.",
      ),
  ),
  page(
    "04   /   처리 순서",
    hero(
      "읽고 판단한 뒤, 필요한 일만 준비합니다.",
      "무엇을 봤는지, 왜 알렸는지, 어디서 멈췄는지를 로컬 기록에 남깁니다.",
    ) +
      grid(
        panel(
          "입력부터 판정까지",
          line("01", "허용한 이벤트 수신") +
            line("02", "흐름 버전 고정") +
            line("03", "원문과 이전 처리 기록 조회") +
            line("04", "행동 · 질문 · 보류 · 침묵"),
        ),
        panel(
          "사용자가 결정하는 단계",
          line("05", "근거를 붙여 초안 작성") +
            line("06", "승인 후 10초간 취소 가능") +
            line("07", "실행 결과를 영수증으로 보관") +
            line("08", "반복된 불편에 변경안 제시"),
        ),
      ),
  ),
  page(
    "05   /   구조",
    hero(
      "한 회의가 처리되는 경로",
      "LangChain 도구와 Deep Agents를 사용합니다. 이 재생에서는 합성 응답으로 도구를 호출합니다.",
    ) +
      line(
        "MacLounge",
        "Mac과 iPhone은 카드와 승인 결정을 기존 연결로 주고받습니다. 앱 없이도 CLI에서 처리합니다.",
      ) +
      line(
        "LangGraph",
        "이벤트가 들어온 시점의 흐름에 고정합니다. 승인 대기 상태를 SQLite에 저장하고 결정이 오면 재개합니다.",
      ) +
      line(
        "Deep Agents",
        "이전 처리, 일정, 메일을 조회한 뒤 근거 ID를 인용해 판정하고 초안과 검토 요청을 만듭니다.",
      ) +
      line(
        "Cottage",
        "Rust 원장은 내용과 근거를 대조합니다. 실행기는 승인된 영수증 하나만 가져갑니다.",
      ),
  ),
  page(
    "06   /   캔버스",
    '<div class="split"><div>' +
      hero(
        "내가 바꾸는<br>흐름",
        "노드를 선택하고 다음 노드를 추가하거나 직접 연결합니다.",
      ) +
      "<p>저장하면 새 버전이 활성화됩니다. 이미 시작한 회의는 이전 버전에서 마칩니다.</p></div>" +
      shot("editor") +
      "</div>",
  ),
  page(
    "07   /   제안과 복원",
    '<div class="split"><div>' +
      hero("세 번의 거절", esc(prop.rationale)) +
      "<p>초록색 노드는 새 경로입니다. 승인하면 다음 내부 회의부터 메모만 남깁니다. 되돌리면 원래의 승인 경로가 복원됩니다.</p></div>" +
      shot("compare") +
      "</div>",
  ),
  page(
    "08   /   승인과 기록",
    hero(
      "받는 사람이나 본문을 바꾸면 다시 묻습니다.",
      "승인은 도구, 인자, 근거 ID의 SHA-256에 묶입니다. 거절·만료·취소된 요청은 실행하지 않습니다.",
    ) +
      panel(
        "실행 기록　·　" + esc(req.args.subject),
        line("수신자", req.args.to) +
          line("초안", req.args.body) +
          line("승인 다이제스트", receipt.digest.slice(0, 28) + "…") +
          line("모의 영수증", receipt.state + "  ·  " + receipt.id),
      ) +
      "<p>재시작 시 결과가 불명확하면 실패를 알리고 자동으로 재실행하지 않습니다.</p>",
  ),
  page(
    "09   /   검증",
    hero(
      "알림 판단은 얼마나 정확했나",
      "실모델로 합성 자료를 평가했습니다. 99220cb의 첫 측정이며 오류 3건도 분모에 포함했습니다.",
    ) +
      grid(
        num("32 / 80", "봉인 시험 · 기대 판정과 일치"),
        num("5 / 37", "행동이 필요한 사례에서 행동"),
        num("75 / 80", "별도 선호 시험 · 20개 글 × 4명"),
      ) +
      line(
        "이전 버전",
        "bb8fdc6에서는 판정 18/80건, 행동 0/37건, 선호 0/80건이 일치했습니다.",
      ) +
      line(
        "후속 메일",
        "필수 3건을 3회 실행해 8/9건에서 초안 또는 검토 요청을 만들었습니다. 외부 발송은 없었습니다.",
      ) +
      line(
        "대본 재생",
        "판정 " +
          score(metrics.test) +
          " · 선호 " +
          score(metrics.persona) +
          " 일치. 미리 정한 응답으로 실행 경로만 확인했습니다.",
      ),
  ),
  page(
    "10   /   재현",
    hero(
      "키 없이 합성 데모 돌리기",
      "기존 MacLounge에는 고양이와 상태 화면, iPhone 거실과 통신이 있었습니다. 이번에 브리지, 원장, 흐름, 에이전트, 캔버스와 평가 도구를 추가했습니다.",
    ) +
      panel(
        "소스의 lounge 디렉터리에서",
        "<pre>maturin develop --locked\nlounge run --replay --fixtures demo --out ./out\npython tests/check_export.py ./out/runs.jsonl</pre>",
      ) +
      "<p>Python 3.12 가상환경과 Rust, maturin이 필요합니다. 상세 설치 순서는 lounge/README.md에 있습니다.</p><p>실모델 시험과 기기 연결은 별도 기록을 확인하세요. 이 데모는 메일과 일정을 외부로 보내지 않습니다.</p>",
  ),
];
const style =
  '@page{size:1440px 810px;margin:0}*{box-sizing:border-box}body{margin:0;background:#f2f4ec;color:#173b36;font-family:"Apple SD Gothic Neo","Noto Sans KR",sans-serif;font-size:24px;word-break:keep-all;line-height:1.52}section{width:1440px;height:810px;position:relative;padding:62px 84px;break-after:page;overflow:hidden;background:#f2f4ec}section:last-child{break-after:auto}header,footer{display:flex;justify-content:space-between;font-size:18px;letter-spacing:1px;font-weight:600}header{border-bottom:1px solid #8fa79e;padding-bottom:17px;margin-bottom:30px}footer{position:absolute;bottom:34px;left:84px;right:84px;opacity:.76}h1,h2,h3{letter-spacing:-.044em;margin:0;line-height:1.22}h1{font-size:55px}h2{font-size:54px}h3{font-size:31px;margin:30px 0 20px}p{font-size:26px;margin:16px 0 22px;max-width:1150px}.grid{display:flex;gap:24px;margin:22px 0}.grid>*{flex:1}article,.stat{background:#fffefa;padding:23px 34px;border-radius:20px}.line{display:grid;grid-template-columns:210px 1fr;gap:22px;padding:13px 0;border-top:1px solid #ced9cf}.grid .line{grid-template-columns:55px 1fr;padding:12px 0}.eyebrow,strong{font-weight:700;color:#26755d}.eyebrow{margin-bottom:20px}big{font-size:52px;line-height:1.1;display:block;font-weight:750}.stat{background:#d8e9ce;padding:18px 25px;font-size:22px}.split{display:grid;grid-template-columns:370px 1fr;gap:36px;align-items:center;height:565px}img{width:100%;border:1px solid #ced9cf;border-radius:15px;max-height:558px;object-fit:contain}.front{background:#143e36;color:#f8f6e9}.cover h1{font-size:130px;color:#cdeca5;margin:75px 0 28px}aside{position:absolute;bottom:115px;color:#cdeca5}pre{margin:0;font:24px/1.65 Menlo,monospace}.front:after{content:"";position:absolute;width:380px;height:380px;right:60px;top:183px;border:35px solid #357363;border-radius:50%;box-shadow:inset 0 0 0 30px #99c8a0}.front:before{content:"";position:absolute;width:130px;height:130px;border-radius:50%;background:#d7ec99;right:220px;top:343px}.film h1{font-size:64px}.film p{font-size:33px}.film article{font-size:26px}.film .line{grid-template-columns:230px 1fr}.film .split h1{font-size:48px}.film .split p{font-size:26px}.film .split{grid-template-columns:370px 1fr}';
const render = (list, film = false) =>
  '<!doctype html><html lang="ko"><meta charset="utf-8"><title>라운지 · 합성 실행 기록</title><style>' +
  style +
  "</style><body>" +
  list
    .map(
      ({ chapter, body }, i) =>
        '<section class="' +
        (i === 0 ? "front " : "") +
        (film ? "film" : "") +
        '"><header><span>' +
        (film
          ? String(i + 1).padStart(2, "0") +
            "   /   " +
            esc(chapter.split("/").pop().trim())
          : chapter) +
        "</span><span>LOUNGE　/　MACLOUNGE</span></header><main>" +
        body +
        "</main><footer><span>합성 재생　·　실제 발송 및 일정 변경 없음　·　" +
        rev.slice(0, 9) +
        "</span><span>" +
        String(i + 1).padStart(2, "0") +
        " / " +
        list.length +
        "</span></footer></section>",
    )
    .join("") +
  "</body></html>";
const clips = [
  pages[0],
  page(
    "01   /   AGENTS.md",
    hero(
      "오늘의 목표를 정합니다.",
      "오전에 본 공고, 오후 시안 회의, 답장할 메일이 한꺼번에 쌓였습니다.",
    ) +
      panel(
        "로컬 프로필",
        line("대상", "1인 창업자") +
          line("목표", "AI 제품 지원사업") +
          line("선호", "집중 중에는 보류"),
      ),
  ),
  page(
    "02   /   읽을거리",
    hero(
      "문서에 2분 머물면",
      "지원 자격에 맞는 공고에서 제출할 일과 기한을 찾습니다.",
    ) +
      panel(
        "120초 · " + events[0].event.subject,
        line("판정", events[0].verdicts[0].rationale) +
          line("일정 검토", events[0].approval_requests[0].args.title) +
          line("승인 후", events[0].receipts[0].state + " · 모의 일정 1건"),
      ),
  ),
  page(
    "03   /   회의 전",
    hero("회의 30분 전, 결정할 일을 봅니다.", brief.verdicts[0].rationale) +
      panel(
        "근거 조회",
        line("일정", brief.event.payload.read_calendar) +
          line("이전 메일", brief.event.payload.read_mail) +
          line("브리프", "내일 공유할 범위를 정하세요."),
      ),
  ),
  page(
    "04   /   회의 후",
    hero(
      "Deep Agents가 근거를 읽고 초안을 씁니다.",
      "후속 메일 요청은 검토 단계에서 멈춥니다.",
    ) +
      panel(
        "lounge trace · " + meeting.event.id,
        line(
          "조회",
          meeting.tools
            .slice(0, 3)
            .map((x) => x.name)
            .join(" → "),
        ) +
          line(
            "준비",
            meeting.tools
              .slice(3)
              .map((x) => x.name)
              .join(" → "),
          ) +
          line(
            "승인 대기",
            meeting.node_runs.find((x) => x.outcome === "interrupted").outcome,
          ),
      ),
  ),
  page(
    "05   /   검토",
    hero(
      "이 내용으로 승인할까요?",
      "제목이나 본문을 수정하면 새 요청을 다시 검토합니다.",
    ) +
      panel(
        "승인 요청 · " + req.id.slice(-8),
        line("받는 사람", req.args.to) +
          line("제목", req.args.subject) +
          line("내용", req.args.body),
      ),
  ),
  page(
    "06   /   승인",
    hero(
      "승인한 뒤에도 10초 동안 취소할 수 있습니다.",
      "시험 시계로 취소 시간을 넘긴 뒤, 실행기가 요청을 한 번 가져갔습니다.",
    ) +
      panel(
        "모의 실행 영수증",
        line("내용 해시", receipt.digest.slice(0, 24) + "…") +
          line(
            "상태",
            meeting.bridge
              .filter((x) => x.type === "receipt")
              .map((x) => x.body.state)
              .join(" → "),
          ) +
          line("실행 횟수", meeting.receipts.length + "회 · 실제 발송 0회"),
      ),
  ),
  page(
    "07   /   침묵",
    hero(
      "처리한 일은 다시 알리지 않습니다.",
      "같은 문서를 다시 열거나 답장한 메일을 만나면 침묵 영수증만 남깁니다.",
    ) +
      panel(
        "카드 없이 남은 기록",
        line(
          events[0].event.subject,
          events[0].silence_receipts[0].reason_code,
        ) + line(events[1].event.subject, events[1].verdicts[0].rationale),
      ),
  ),
  page(
    "08   /   집중",
    hero(
      "집중 중에는 보류합니다.",
      "25분간 편집기에 머무는 동안 급하지 않은 자료가 왔습니다.",
    ) +
      panel(
        "하루 마무리",
        line("보류", events[4].verdicts[0].rationale) +
          line("18시 보고", events[5].verdicts[0].rationale),
      ),
  ),
  page(
    "09   /   거절",
    hero(
      "사내 회의에는 메일이 필요 없었습니다.",
      "세 번 모두 거절했습니다. 실행 영수증은 생기지 않았습니다.",
    ) +
      panel(
        "사내 일대일",
        rejected
          .map((t) =>
            line(t.event.subject, "거절　·　실행 " + t.receipts.length + "건"),
          )
          .join(""),
      ),
  ),
  pages[6],
  page(
    "경로 확인",
    '<div class="split"><div>' +
      hero("바뀌는 일곱 건", "회의 한 건을 선택하면 전후 경로가 표시됩니다.") +
      "<p>검토를 끝낸 뒤 승인해야 다음 회의부터 적용됩니다.</p></div>" +
      shot("path") +
      "</div>",
  ),
  pages[5],
  page(
    "되돌리기",
    '<div class="split"><div>' +
      hero(
        "원래 흐름으로",
        "첫 버전을 복원했습니다. 두 번째 버전의 변경 이력도 남습니다.",
      ) +
      "</div>" +
      shot("rollback") +
      "</div>",
  ),
  page(
    "12   /   버전 기록",
    hero(
      "승인한 뒤의 회의와 되돌린 뒤의 회의",
      "실행 중이던 회의는 처음 버전에 고정됩니다.",
    ) +
      panel(
        "같은 유형의 사내 회의",
        events
          .slice(-2)
          .map((t) =>
            line(
              "버전 " + t.event.graph_versions.meeting,
              t.drafts[0].type +
                "　·　승인 요청 " +
                t.approval_requests.length +
                "건",
            ),
          )
          .join(""),
      ),
  ),
  page(
    "13   /   개인화",
    hero(
      "같은 문서, 다른 목표",
      "합성 프로필 네 개로 문서 20건씩을 재생했습니다.",
    ) +
      panel(
        "AI 제품 지원사업 문서 · 합성 판정",
        line("창업자", "목표와 일치하여 요약 카드 생성") +
          line("연구자", "논문 검토 목표와 달라 침묵") +
          line(
            "검증 한계",
            "이 재생으로는 모델 정확도와 시간 절약을 평가할 수 없습니다",
          ),
      ),
  ),
  page(
    "14   /   결과",
    hero(
      "결정의 근거와 실행 결과를 함께 남깁니다.",
      "네 판정과 거절, 제안, 승인, 되돌리기를 로컬 기록으로 확인할 수 있습니다.",
    ) +
      grid(
        num(events.length + "건", "이벤트"),
        num(rows.length + "줄", "내보낸 기록"),
        num("2건", "모의 실행 영수증"),
      ) +
      panel(
        "같은 데모 실행",
        "<pre>lounge run --replay --fixtures demo --out ./out</pre>",
      ),
  ),
];
const browser = await chromium.launch();
try {
  const tab = await browser.newPage({ viewport: { width: 1440, height: 810 } });
  for (const film of guideOnly ? [false] : [false, true]) {
    const html = render(film ? clips : pages, film);
    write(output + (film ? "/film.html" : "/guide.html"), html);
    await tab.setContent(html);
    await tab.evaluate(() => document.fonts.ready);
    const overflow = await tab
      .locator("section")
      .evaluateAll((ss) =>
        ss.map((s) =>
          Math.ceil(
            s.querySelector("main").getBoundingClientRect().bottom -
              s.querySelector("footer").getBoundingClientRect().top,
          ),
        ),
      );
    console.log("overflow check", overflow);
    if (overflow.some((x) => x > 0)) throw Error("overflow");
    if (!film)
      await tab.pdf({
        path: output + "/pdf/lounge.pdf",
        printBackground: true,
        preferCSSPageSize: true,
      });
    else
      for (let i = 0; i < clips.length; i++)
        await tab
          .locator("section")
          .nth(i)
          .screenshot({ path: output + "/frames/" + i + ".png" });
  }
} finally {
  await browser.close();
}
if (guideOnly) process.exit(0);
write(
  output + "/timeline.txt",
  clips
    .map(
      (_, i) =>
        "file 'frames/" +
        i +
        ".png'\nduration " +
        [7, 12, 11, 10, 10, 10, 10, 10, 10, 10, 11, 7, 7, 7, 8, 11, 11][i],
    )
    .join("\n") + "\nfile 'frames/16.png'\n",
);
execFileSync(
  "ffmpeg",
  [
    "-loglevel",
    "error",
    "-y",
    "-f",
    "concat",
    "-safe",
    "0",
    "-i",
    "timeline.txt",
    "-vf",
    "fps=12,format=yuv420p",
    "-c:v",
    "libx264",
    "-crf",
    "17",
    "-preset",
    "fast",
    "-movflags",
    "+faststart",
    "lounge.mp4",
  ],
  { cwd: resolve(output) },
);
