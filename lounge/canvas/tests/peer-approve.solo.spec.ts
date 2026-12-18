import { expect, test } from "@playwright/test";

// On a host of its own (check.sh): one window decides the proposal the other has open.
const url = () =>
  "http://127.0.0.1:7788/canvas/#" + process.env.LOUNGE_TEST_TOKEN;

const choice = "Approve";
{
  test(`a proposal approved in another window closes here without a request`, async ({
    browser,
  }) => {
    const here = await browser.newPage(),
      there = await browser.newPage();
    const sent: string[] = [];
    here.on("request", (r) => {
      if (r.url().endsWith("/decision")) sent.push(r.method());
    });
    for (const page of [here, there]) {
      await page.goto(url());
      await page
        .getByText("Save notes only for internal meetings of up to two people?")
        .first()
        .click();
      await expect(page.locator("tbody tr")).toHaveCount(7);
    }
    await there.getByRole("button", { name: choice, exact: true }).click();
    await expect(there.locator("tbody tr")).toHaveCount(0);
    // The other window learns of it from the socket alone: no click, no reload.
    await expect(here.locator("tbody tr")).toHaveCount(0);
    await expect(
      here.getByRole("button", { name: "Approve", exact: true }),
    ).toHaveCount(0);
    expect(sent).toEqual([]);
  });
}
