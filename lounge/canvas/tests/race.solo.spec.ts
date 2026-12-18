import { expect, test } from "@playwright/test";

// On a host of its own (check.sh): it approves the host's proposal, which the other files read as pending.
const url = () =>
  "http://127.0.0.1:7788/canvas/#" + process.env.LOUNGE_TEST_TOKEN;

test("a refresh that comes back after an approval does not reopen the approved proposal", async ({
  page,
}) => {
  await page.goto(url());
  await page
    .getByText("Save notes only for internal meetings of up to two people?")
    .first()
    .click();
  await expect(page.locator("tbody tr")).toHaveCount(7);
  // The decision answers slowly and the read the version notice starts answers later still.
  const slowed: string[] = [];
  await page.route("**/proposals/**", async (route) => {
    slowed.push(route.request().method());
    const upstream = await route.fetch();
    await new Promise((r) =>
      setTimeout(r, route.request().method() === "POST" ? 320 : 700),
    );
    await route.fulfill({ response: upstream });
  });
  await page.getByRole("button", { name: "Approve", exact: true }).click();
  await expect(page.getByText("Active v2")).toBeVisible();
  await page.waitForTimeout(1700);
  // Both delays happened: the decision, and a read of the proposal that started after it.
  expect(slowed[0]).toBe("POST");
  expect(slowed.slice(1)).toContain("GET");
  await expect(page.locator("tbody tr")).toHaveCount(0);
  await expect(page.getByText(/This proposal differs from the current version/)).toHaveCount(0);
  await expect(page.locator('.workspace [data-id="small"]')).toBeVisible();
});
