import { test, expect } from "@playwright/test";
test("persist a connected node, inspect seven changes, apply and restore", async ({
  page,
}) => {
  test.setTimeout(90000);
  await page.goto(
    "http://127.0.0.1:7788/canvas/#" + process.env.LOUNGE_TEST_TOKEN,
  );
  await page.getByRole("button", { name: "읽을거리", exact: true }).click();
  await page.locator('[data-id="show"]').click();
  await page.getByRole("button", { name: "카드 추가" }).click();
  await page.getByRole("button", { name: "저장", exact: true }).click();
  await expect(page.getByText("활성 v2")).toBeVisible();
  await page.reload();
  await page.getByRole("button", { name: "읽을거리", exact: true }).click();
  // The reading flow has eight steps, one for each action its approval can approve, so the new card is the ninth.
  await expect(page.locator('[data-id="card_9"]')).toBeVisible();
  await page
    .getByText("사내 두 명 이하 회의는 메모만 남길까요?")
    .first()
    .click();
  await expect(page.locator("tbody tr")).toHaveCount(7);
  await expect(page.getByText("활성 v1")).toBeVisible({ timeout: 2000 });
  await page.screenshot({ path: "test-results/compare.png", fullPage: true });
  await page.locator("tbody tr").first().click();
  await expect(page.locator(".plot .blue").first()).toBeVisible();
  await page.screenshot({ path: "test-results/path.png", fullPage: true });
  await page.getByRole("button", { name: "승인", exact: true }).click();
  await expect(page.getByText("활성 v2")).toBeVisible();
  await expect(page.locator('.workspace [data-id="small"]')).toBeVisible();
  await expect(
    page.getByRole("heading", { name: "회의 앞뒤", exact: true }),
  ).toBeVisible();
  await expect(page.locator("tbody tr")).toHaveCount(0);
  await page.screenshot({ path: "test-results/editor.png", fullPage: true });
  await page.getByRole("button", { name: "v1로 되돌리기" }).click();
  await expect(page.getByText("활성 v3")).toBeVisible();
  await expect(page.locator('[data-id="small"]')).toHaveCount(0);
  await page.screenshot({ path: "test-results/rollback.png", fullPage: true });
  const hashes = await page
    .locator("[data-hash]")
    .evaluateAll((nodes) => nodes.map((n) => n.getAttribute("data-hash")));
  expect(hashes[0]).toBe(hashes[2]);
  expect(hashes[1]).not.toBe(hashes[0]);
});
