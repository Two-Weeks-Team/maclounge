// Exercise the local form without submitting or saving a real label.
import assert from "node:assert/strict";
import { chromium } from "playwright";
import { readFile } from "node:fs/promises";
import { pathToFileURL } from "node:url";
import { resolve } from "node:path";
const folder = resolve(process.argv[2]);
const browser = await chromium.launch();
try {
  const page = await browser.newPage();
  const errors = [];
  page.on("pageerror", (e) => errors.push(e.message));
  await page.route(/^https?:/, (route) => {
    errors.push("network");
    return route.abort();
  });
  for (const who of ["A", "B"]) {
    const url = pathToFileURL(resolve(folder, who + ".html")).href;
    await page.goto(url);
    assert.equal(await page.locator("#progress").textContent(), "0 / 200");
    assert.equal(await page.locator("#select option").count(), 200);
    await page.getByRole("button", { name: "Hold" }).click();
    await page.locator("#next").click();
    const pending = page.waitForEvent("download");
    await page.locator("#save").click();
    const file = await pending;
    assert.equal(file.suggestedFilename(), who + ".json");
    const local = await file.path();
    assert.equal(
      JSON.parse(await readFile(local, "utf8")).ratings[0].decision,
      "hold",
    );
    await page.reload();
    await page.locator("#file").setInputFiles(local);
    await page.waitForFunction(
      () => document.getElementById("progress").textContent === "1 / 200",
    );
    await page
      .locator("#file")
      .setInputFiles(
        resolve(folder, (who === "A" ? "B" : "A") + ".template.json"),
      );
    await page.waitForFunction(() =>
      document.getElementById("message").textContent.includes("Check the data version, reviewer and file format."),
    );
    await file.delete();
    console.log(
      who,
      "200 unlabeled rows; local save, resume and wrong reviewer check passed",
    );
  }
  assert.deepEqual(errors, []);
} finally {
  await browser.close();
}
