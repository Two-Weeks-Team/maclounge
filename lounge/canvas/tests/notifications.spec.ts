import { test, expect } from "@playwright/test";
const at =
  "http://127.0.0.1:7788/canvas/notifications#" + process.env.LOUNGE_TEST_TOKEN;
const auth = { Authorization: "Bearer " + process.env.LOUNGE_TEST_TOKEN };

test("two people keep their own rules; preview, save, refuse a stale edit, reject and restore", async ({
  page,
  browser,
  request,
}) => {
  test.setTimeout(90000);
  await page.goto(at);
  await expect(
    page.getByRole("heading", { name: "민지의 알림 규칙 · v0" }),
  ).toBeVisible();
  // Minji: at most two a day. Saved, and kept after the page is opened again.
  await page.getByLabel("하루 최대").fill("2");
  await page.getByRole("button", { name: "저장", exact: true }).click();
  await expect(
    page.getByRole("heading", { name: "민지의 알림 규칙 · v1" }),
  ).toBeVisible();
  // Doyun: New York time, no quiet hours.
  await page.getByRole("button", { name: "도윤" }).click();
  await expect(
    page.getByRole("heading", { name: "도윤의 알림 규칙 · v0" }),
  ).toBeVisible();
  await page.getByLabel("시간대").fill("America/New_York");
  await page.getByLabel("조용한 시간 시작").fill("00:00");
  await page.getByLabel("조용한 시간 끝").fill("00:00");
  await page.getByRole("button", { name: "저장", exact: true }).click();
  await expect(
    page.getByRole("heading", { name: "도윤의 알림 규칙 · v1" }),
  ).toBeVisible();
  // Opened again: the host keeps each rule.
  await page.reload();
  await expect(
    page.getByRole("heading", { name: "민지의 알림 규칙 · v1" }),
  ).toBeVisible();
  await expect(page.getByLabel("하루 최대")).toHaveValue("2");
  await page.getByRole("button", { name: "도윤" }).click();
  await expect(page.getByLabel("시간대")).toHaveValue("America/New_York");

  // The same proposed rule on the same past events: each person sees their own before and after, side by side.
  const proposed = { policy: { max_per_day: 1, min_gap_minutes: 60 } };
  const views = await Promise.all(
    ["민지", "도윤"].map((p) =>
      request
        .post(
          "http://127.0.0.1:7788/people/" +
            encodeURIComponent(p) +
            "/policy/preview",
          {
            headers: auth,
            data: proposed,
          },
        )
        .then((r) => r.json()),
    ),
  );
  expect(views[0].before).not.toEqual(views[1].before);
  for (const v of views) expect(v.kind).toBe("expected");
  await page.getByLabel("하루 최대").fill("1");
  await page.getByRole("button", { name: "미리보기" }).click();
  await expect(page.getByRole("region", { name: "미리보기" })).toBeVisible();
  await expect(page.locator('[data-measure="interventions"] td')).toHaveCount(
    3,
  );
  // No label from Doyun: what was judged is unmeasured, not zero.
  await expect(page.locator('[data-measure="fatigue"] td').nth(1)).toHaveText(
    "미측정",
  );
  // A preview changes nothing.
  await page.reload();
  await expect(
    page.getByRole("heading", { name: "민지의 알림 규칙 · v1" }),
  ).toBeVisible();
  await page.getByRole("button", { name: "도윤" }).click();
  await expect(page.getByLabel("하루 최대")).toHaveValue("8");

  // Two devices editing version 1: the second save is refused and nothing of it is kept.
  const other = await browser.newPage();
  await other.goto(at);
  await page.getByRole("button", { name: "민지" }).click();
  await expect(
    other.getByRole("heading", { name: "민지의 알림 규칙 · v1" }),
  ).toBeVisible();
  await page.getByLabel("하루 최대").fill("4");
  await page.getByRole("button", { name: "저장", exact: true }).click();
  await expect(
    page.getByRole("heading", { name: "민지의 알림 규칙 · v2" }),
  ).toBeVisible();
  await other.getByLabel("하루 최대").fill("9");
  await other.getByRole("button", { name: "저장", exact: true }).click();
  await expect(other.getByRole("alert")).toHaveText(
    "다른 기기에서 먼저 바뀌었습니다. 다시 읽어 주세요",
  );
  await page.reload();
  await expect(page.getByLabel("하루 최대")).toHaveValue("4");

  // A rejected proposal is never applied.
  await page.getByLabel("하루 최대").fill("1");
  await page.getByRole("button", { name: "제안으로 남기기" }).click();
  await page.getByRole("button", { name: "거절" }).click();
  await expect(page.locator('[data-status="rejected"]')).toBeVisible();
  await expect(page.getByLabel("하루 최대")).toHaveValue("4");
  await expect(
    page.getByRole("heading", { name: "민지의 알림 규칙 · v2" }),
  ).toBeVisible();

  // The digest time is part of the rule.
  await expect(page.getByLabel("요약 시각")).toHaveValue("09:00");

  // Restore version 1 as version 3.
  await page.getByLabel("복원할 판본").selectOption("1");
  await expect(
    page.getByRole("heading", { name: "민지의 알림 규칙 · v3" }),
  ).toBeVisible();
  await expect(page.getByLabel("하루 최대")).toHaveValue("2");
  await page.screenshot({
    path: "test-results/notifications.png",
    fullPage: true,
  });
});
