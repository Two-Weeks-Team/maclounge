import { test, expect } from "@playwright/test";
test("persist a connected node, inspect seven changes, apply and restore", async ({
  page,
}) => {
  test.setTimeout(90000);
  await page.goto(
    "http://127.0.0.1:7788/canvas/#" + process.env.LOUNGE_TEST_TOKEN,
  );
  await page.getByRole("button", { name: "Reading", exact: true }).click();
  await page.locator('[data-id="show"]').click();
  await page.getByRole("button", { name: "Add card node" }).click();
  await page.getByRole("button", { name: "Save", exact: true }).click();
  await expect(page.getByText("Active v2")).toBeVisible();
  await page.reload();
  await page.getByRole("button", { name: "Reading", exact: true }).click();
  // The reading flow has eight steps, one for each action its approval can approve, so the new card is the ninth.
  await expect(page.locator('[data-id="card_9"]')).toBeVisible();
  await page
    .getByText("Save notes only for internal meetings of up to two people?")
    .first()
    .click();
  await expect(page.locator("tbody tr")).toHaveCount(7);
  await expect(page.getByText("Active v1")).toBeVisible({ timeout: 2000 });
  await page.screenshot({ path: "test-results/compare.png", fullPage: true });
  await page.locator("tbody tr").first().click();
  await expect(page.locator(".plot .blue").first()).toBeVisible();
  await page.screenshot({ path: "test-results/path.png", fullPage: true });
  await page.getByRole("button", { name: "Approve", exact: true }).click();
  await expect(page.getByText("Active v2")).toBeVisible();
  await expect(page.locator('.workspace [data-id="small"]')).toBeVisible();
  await expect(
    page.getByRole("heading", { name: "Meeting prep & follow-up", exact: true }),
  ).toBeVisible();
  await expect(page.locator("tbody tr")).toHaveCount(0);
  await page.screenshot({ path: "test-results/editor.png", fullPage: true });
  await page.getByRole("button", { name: "Roll back to v1" }).click();
  await expect(page.getByText("Active v3")).toBeVisible();
  await expect(page.locator('[data-id="small"]')).toHaveCount(0);
  await page.screenshot({ path: "test-results/rollback.png", fullPage: true });
  const hashes = await page
    .locator("[data-hash]")
    .evaluateAll((nodes) => nodes.map((n) => n.getAttribute("data-hash")));
  expect(hashes[0]).toBe(hashes[2]);
  expect(hashes[1]).not.toBe(hashes[0]);
});
