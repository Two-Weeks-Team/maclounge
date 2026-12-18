import { test, expect, Page } from "@playwright/test";
import { readFileSync } from "node:fs";
import * as C from "../contracts";

const examples = JSON.parse(
  readFileSync(new URL("./examples.json", import.meta.url), "utf8"),
);
const { ok, errors } = examples;
const proposal = ok.proposal;

test.describe("what the host answers", () => {
  test("every answer server.py gives passes, and its errors read as errors", () => {
    expect(C.check(C.Flow.array(), ok.flows).ok).toBe(true);
    expect(C.check(C.Proposal.array(), ok.proposals).ok).toBe(true);
    expect(C.check(C.Proposal, ok.proposal).ok).toBe(true);
    expect(C.check(C.Version.array(), ok.versions).ok).toBe(true);
    expect(C.check(C.Spec, ok.spec).ok).toBe(true);
    expect(C.check(C.Heat, ok.heat).ok).toBe(true);
    expect(C.check(C.EventItem.array(), ok.events).ok).toBe(true);
    expect(C.check(C.Schemas, ok.schemas).ok).toBe(true);
    expect(C.check(C.Patch, proposal.patch).ok).toBe(true);
    for (const [, body] of Object.values<any>(errors))
      expect(C.check(C.ApiError, body).ok).toBe(true);
  });

  test("broken JSON, missing fields, unknown kinds and wrong values are refused", () => {
    expect(C.parseText(C.Patch, "{ops: [}").code).toBe("Invalid JSON");
    const { base_hash, ...noHash } = proposal.patch;
    expect(C.check(C.Patch, noHash).ok).toBe(false);
    expect(
      C.check(C.Patch, { ...proposal.patch, ops: [{ op: "drop_table" }] }).ok,
    ).toBe(false);
    expect(C.check(C.Patch, { ...proposal.patch, base_version: "1" }).ok).toBe(
      false,
    );
    expect(C.check(C.Patch, { ...proposal.patch, ops: [] }).ok).toBe(false);
    expect(C.check(C.Proposal, { ...proposal, status: "maybe" }).ok).toBe(
      false,
    );
    expect(C.check(C.Spec, { ...ok.spec, nodes: [{ id: "x" }] }).ok).toBe(
      false,
    );
    expect(
      C.parseText(C.LiveFrame, '{"seq":1,"type":"wipe","body":{}}').ok,
    ).toBe(false);
    expect(
      C.parseText(
        C.LiveFrame,
        '{"seq":1,"type":"version","body":{"flow_id":"m"}}',
      ).ok,
    ).toBe(false);
    expect(C.parseText(C.LiveFrame, "not json").ok).toBe(false);
    expect(
      C.parseText(
        C.LiveFrame,
        '{"seq":2,"type":"version","body":{"flow_id":"meeting","version":2}}',
      ).ok,
    ).toBe(true);
    expect(C.paramValue({ type: "integer" }, "1.5").ok).toBe(false);
    expect(C.paramValue({ type: "array" }, '"a"').ok).toBe(false);
    expect(C.paramValue({ type: "string" }, "as is").value).toBe("as is");
  });

  test("a proposal made from another version, or already decided, is stale", () => {
    expect(C.stale(proposal, proposal.patch.base_version)).toBe(false);
    expect(C.stale(proposal, proposal.patch.base_version + 1)).toBe(true);
    expect(
      C.stale({ ...proposal, status: "approved" }, proposal.patch.base_version),
    ).toBe(true);
  });
});

// The screen: the host's real flows, with the proposal served from the recorded example so the editor spec cannot
// change it underneath, and every decision request counted and stopped before it reaches the host.
async function open(page: Page, served = proposal) {
  const sent: any[] = [];
  await page.route("**/proposals", (r) => r.fulfill({ json: [served] }));
  await page.route("**/proposals/" + served.id, (r) =>
    r.fulfill({ json: served }),
  );
  await page.route("**/decision", (r) => {
    sent.push(r.request().postDataJSON());
    return r.fulfill({ json: { status: "approved", version: 2 } });
  });
  await page.goto(
    "http://127.0.0.1:7788/canvas/#" + process.env.LOUNGE_TEST_TOKEN,
  );
  return sent;
}

test.describe("the canvas", () => {
  test("a malformed or broken patch is never sent", async ({ page }) => {
    const sent = await open(page);
    await page.getByText(proposal.title).first().click();
    await page.getByText("Edit patch").click();
    const box = page.locator("textarea");
    for (const [text, why] of [
      ["{ops: [}", "Invalid JSON"],
      [
        JSON.stringify({ ...proposal.patch, ops: [{ op: "drop_table" }] }),
        "Invalid format",
      ],
      [JSON.stringify({ ...proposal.patch, base_version: 99 }), "based on a different version"],
    ]) {
      await box.fill(text);
      await page.getByRole("button", { name: "Approve with edits" }).click();
      await expect(page.getByRole("alert")).toContainText(why);
    }
    await page.screenshot({
      path: "test-results/contract-patch.png",
      fullPage: true,
    });
    expect(sent).toEqual([]);
    await box.fill(JSON.stringify(proposal.patch));
    await page.getByRole("button", { name: "Approve with edits" }).click();
    await expect.poll(() => sent.length).toBe(1);
    expect(sent[0].patch.base_hash).toBe(proposal.patch.base_hash);
  });

  test("a proposal made before the flow changed cannot be decided", async ({
    page,
  }) => {
    // The flow moved on to a newer version while the proposal still names the old one.
    await page.route("**/flows", async (r) => {
      const flows = await (await r.fetch()).json();
      await r.fulfill({
        json: flows.map((f) =>
          f.id === proposal.flow_id
            ? { ...f, active_version: f.active_version + 1 }
            : f,
        ),
      });
    });
    const sent = await open(page);
    await page.getByText(proposal.title).first().click();
    await expect(page.getByRole("status")).toContainText(
      "differs from the current version",
    );
    await page.getByText("Edit patch").click();
    for (const name of ["Reject", "Approve", "Approve with edits"])
      await expect(
        page.getByRole("button", { name, exact: true }),
      ).toBeDisabled();
    await page.screenshot({
      path: "test-results/contract-stale.png",
      fullPage: true,
    });
    expect(sent).toEqual([]);
  });

  test("a new version on /live locks the open proposal; junk frames change nothing", async ({
    page,
  }) => {
    let socket;
    await page.routeWebSocket(/\/live$/, (ws) => {
      socket = ws;
      ws.connectToServer();
    });
    const sent = await open(page);
    await page.getByText(proposal.title).first().click();
    await expect(
      page.getByRole("button", { name: "Approve", exact: true }),
    ).toBeEnabled();
    await expect.poll(() => !!socket).toBe(true);
    socket.send("not json");
    socket.send(JSON.stringify({ seq: 1, type: "wipe", body: {} }));
    socket.send(
      JSON.stringify({ seq: 2, type: "version", body: { flow_id: "meeting" } }),
    );
    await expect(page.locator("body")).toHaveAttribute("data-dropped", "3");
    await expect(
      page.getByRole("button", { name: "Approve", exact: true }),
    ).toBeEnabled();
    socket.send(
      JSON.stringify({
        seq: 3,
        type: "version",
        body: { flow_id: proposal.flow_id, version: 2 },
      }),
    );
    await expect(
      page.getByRole("button", { name: "Approve", exact: true }),
    ).toBeDisabled();
    await expect(page.getByRole("status")).toBeVisible();
    expect(sent).toEqual([]);
  });

  test("a malformed answer keeps the screen it had", async ({ page }) => {
    await open(page);
    await expect(
      page.getByRole("heading", { name: "Meeting prep & follow-up", exact: true }),
    ).toBeVisible();
    await page.route("**/flows/reading/heat", (r) =>
      r.fulfill({ json: { t: { runs: "many" } } }),
    );
    await page.getByRole("button", { name: "Reading", exact: true }).click();
    await expect(page.getByRole("alert")).toContainText("Response: Invalid format");
    await expect(
      page.getByRole("heading", { name: "Meeting prep & follow-up", exact: true }),
    ).toBeVisible();
  });

  test("a parameter of the wrong type never reaches a save", async ({
    page,
  }) => {
    await open(page);
    const puts: any[] = [];
    await page.route("**/flows/meeting", (r) =>
      r.request().method() === "PUT"
        ? (puts.push(r.request().postDataJSON()), r.abort())
        : r.fallback(),
    );
    await page.locator('[data-id="notes"]').click();
    const field = page.getByLabel("actions");
    await field.fill('"send_email"');
    await expect(page.getByRole("alert")).toContainText("Invalid format");
    await page.getByRole("button", { name: "Save", exact: true }).click();
    await expect.poll(() => puts.length).toBe(1);
    expect(puts[0].nodes.find((n) => n.id === "notes").params.actions).toEqual([
      "send_email",
    ]);
  });
});

// Answers that pass as JSON but miss what the screen draws, or belong to another flow, leave the screen as it was.
for (const [variant, change] of [
  ["a version without its date", (d) => (delete d[0].created_at, d)],
  ["a version of another flow", (d) => ((d[0].flow_id = "unrelated-flow"), d)],
  ["a version number as text", (d) => ((d[0].version = "1"), d)],
] as const)
  test("the screen stays when the host sends " + variant, async ({ page }) => {
    const errors: string[] = [];
    page.on("pageerror", (e) => errors.push(e.message));
    await open(page);
    await expect(page.locator("aside [data-hash]").first()).toBeVisible();
    const before = await page.locator("aside [data-hash]").count();
    await page.route("**/flows/meeting/versions", async (r) =>
      r.fulfill({ json: change(await (await r.fetch()).json()) }),
    );
    await page.getByRole("button", { name: "Meeting prep & follow-up", exact: true }).click();
    await expect(page.getByRole("alert")).toBeVisible();
    expect(errors).toEqual([]);
    expect(await page.locator("aside [data-hash]").count()).toBe(before);
  });

test("the screen stays when a flow comes without its policy", async ({
  page,
}) => {
  const errors: string[] = [];
  page.on("pageerror", (e) => errors.push(e.message));
  await open(page);
  await expect(page.locator("aside [data-hash]").first()).toBeVisible();
  await page.route("**/flows/meeting/versions/*", async (r) => {
    const s = await (await r.fetch()).json();
    delete s.policy;
    await r.fulfill({ json: s });
  });
  await page.getByRole("button", { name: "Meeting prep & follow-up", exact: true }).click();
  await expect(page.getByRole("alert")).toBeVisible();
  expect(errors).toEqual([]);
  await expect(
    page.getByRole("heading", { name: "Meeting prep & follow-up", exact: true }),
  ).toBeVisible();
  await expect(page.locator("aside [data-hash]").first()).toBeVisible();
});
