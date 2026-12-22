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
    page.getByRole("heading", { name: "Minji's notification rules · v0" }),
  ).toBeVisible();
  // Minji: at most two a day. Saved, and kept after the page is opened again.
  await page.getByLabel("Max per day").fill("2");
  await page.getByRole("button", { name: "Save", exact: true }).click();
  await expect(
    page.getByRole("heading", { name: "Minji's notification rules · v1" }),
  ).toBeVisible();
  // Doyun: New York time, no quiet hours.
  await page.getByRole("button", { name: "Doyun" }).click();
  await expect(
    page.getByRole("heading", { name: "Doyun's notification rules · v0" }),
  ).toBeVisible();
  await page.getByLabel("Time zone").fill("America/New_York");
  await page.getByLabel("Quiet hours start").fill("00:00");
  await page.getByLabel("Quiet hours end").fill("00:00");
  await page.getByRole("button", { name: "Save", exact: true }).click();
  await expect(
    page.getByRole("heading", { name: "Doyun's notification rules · v1" }),
  ).toBeVisible();
  // Opened again: the host keeps each rule.
  await page.reload();
  await expect(
    page.getByRole("heading", { name: "Minji's notification rules · v1" }),
  ).toBeVisible();
  await expect(page.getByLabel("Max per day")).toHaveValue("2");
  await page.getByRole("button", { name: "Doyun" }).click();
  await expect(page.getByLabel("Time zone")).toHaveValue("America/New_York");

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
  await page.getByLabel("Max per day").fill("1");
  await page.getByRole("button", { name: "Preview" }).click();
  await expect(page.getByRole("region", { name: "Preview" })).toBeVisible();
  await expect(page.locator('[data-measure="interventions"] td')).toHaveCount(
    3,
  );
  // No label from Doyun: what was judged is unmeasured, not zero.
  await expect(page.locator('[data-measure="fatigue"] td').nth(1)).toHaveText(
    "Not measured",
  );
  // A preview changes nothing.
  await page.reload();
  await expect(
    page.getByRole("heading", { name: "Minji's notification rules · v1" }),
  ).toBeVisible();
  await page.getByRole("button", { name: "Doyun" }).click();
  await expect(page.getByLabel("Max per day")).toHaveValue("8");

  // Two devices editing version 1: the second save is refused and nothing of it is kept.
  const other = await browser.newPage();
  await other.goto(at);
  // Even a single render of the old editor can take input for the new person.
  const switched = await page.evaluateHandle(() => {
    let stale = false;
    const observer = new MutationObserver(() => {
      if (
        document.querySelector('button[aria-pressed="true"]')?.textContent ===
          "Minji" &&
        document.querySelector("h2")?.textContent?.startsWith("Doyun's") &&
        document.querySelector('[aria-label="Max per day"]:enabled')
      )
        stale = true;
    });
    observer.observe(document.body, {
      attributes: true,
      childList: true,
      subtree: true,
    });
    return () => {
      observer.disconnect();
      return stale;
    };
  });
  await page.getByRole("button", { name: "Minji" }).click();
  await expect(
    page.getByRole("heading", { name: "Minji's notification rules · v1" }),
  ).toBeVisible();
  await expect(page.getByLabel("Max per day")).toHaveValue("2");
  expect(await switched.evaluate((finish) => finish())).toBe(false);
  await expect(
    other.getByRole("heading", { name: "Minji's notification rules · v1" }),
  ).toBeVisible();
  await page.getByLabel("Max per day").fill("4");
  await expect(page.getByLabel("Max per day")).toHaveValue("4");
  await page.getByRole("button", { name: "Save", exact: true }).click();
  await expect(
    page.getByRole("heading", { name: "Minji's notification rules · v2" }),
  ).toBeVisible();
  await other.getByLabel("Max per day").fill("9");
  await other.getByRole("button", { name: "Save", exact: true }).click();
  await expect(other.getByRole("alert")).toHaveText(
    "Changed on another device first. Reload and try again.",
  );
  await page.reload();
  await expect(page.getByLabel("Max per day")).toHaveValue("4");

  // A rejected proposal is never applied.
  await page.getByLabel("Max per day").fill("1");
  await page.getByRole("button", { name: "Save as proposal" }).click();
  await page.getByRole("button", { name: "Reject" }).click();
  await expect(page.locator('[data-status="rejected"]')).toBeVisible();
  await expect(page.getByLabel("Max per day")).toHaveValue("4");
  await expect(
    page.getByRole("heading", { name: "Minji's notification rules · v2" }),
  ).toBeVisible();

  // The digest time is part of the rule.
  await expect(page.getByLabel("Digest time")).toHaveValue("09:00");

  // Restore version 1 as version 3.
  await page.getByLabel("Version to restore").selectOption("1");
  await expect(
    page.getByRole("heading", { name: "Minji's notification rules · v3" }),
  ).toBeVisible();
  await expect(page.getByLabel("Max per day")).toHaveValue("2");
  await page.screenshot({
    path: "test-results/notifications.png",
    fullPage: true,
  });
});
