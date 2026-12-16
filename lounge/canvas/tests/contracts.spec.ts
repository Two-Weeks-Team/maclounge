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
    expect(C.parseText(C.Patch, "{ops: [}").code).toBe("JSON 형식 오류");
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
    expect(C.paramValue({ type: "string" }, "그대로").value).toBe("그대로");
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
    await page.getByText("패치 편집").click();
    const box = page.locator("textarea");
    for (const [text, why] of [
      ["{ops: [}", "JSON 형식 오류"],
      [
        JSON.stringify({ ...proposal.patch, ops: [{ op: "drop_table" }] }),
        "형식 오류",
      ],
      [JSON.stringify({ ...proposal.patch, base_version: 99 }), "기준 판본"],
    ]) {
      await box.fill(text);
      await page.getByRole("button", { name: "수정 후 승인" }).click();
      await expect(page.getByRole("alert")).toContainText(why);
    }
    await page.screenshot({
      path: "test-results/contract-patch.png",
      fullPage: true,
    });
    expect(sent).toEqual([]);
    await box.fill(JSON.stringify(proposal.patch));
    await page.getByRole("button", { name: "수정 후 승인" }).click();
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
      "지금 판본과 다르거나",
    );
    await page.getByText("패치 편집").click();
    for (const name of ["거절", "승인", "수정 후 승인"])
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
      page.getByRole("button", { name: "승인", exact: true }),
    ).toBeEnabled();
    await expect.poll(() => !!socket).toBe(true);
    socket.send("not json");
    socket.send(JSON.stringify({ seq: 1, type: "wipe", body: {} }));
    socket.send(
      JSON.stringify({ seq: 2, type: "version", body: { flow_id: "meeting" } }),
    );
    await expect(page.locator("body")).toHaveAttribute("data-dropped", "3");
    await expect(
      page.getByRole("button", { name: "승인", exact: true }),
    ).toBeEnabled();
    socket.send(
      JSON.stringify({
        seq: 3,
        type: "version",
        body: { flow_id: proposal.flow_id, version: 2 },
      }),
    );
    await expect(
      page.getByRole("button", { name: "승인", exact: true }),
    ).toBeDisabled();
    await expect(page.getByRole("status")).toBeVisible();
    expect(sent).toEqual([]);
  });

  test("a malformed answer keeps the screen it had", async ({ page }) => {
    await open(page);
    await expect(
      page.getByRole("heading", { name: "회의 앞뒤", exact: true }),
    ).toBeVisible();
    await page.route("**/flows/reading/heat", (r) =>
      r.fulfill({ json: { t: { runs: "many" } } }),
    );
    await page.getByRole("button", { name: "읽을거리", exact: true }).click();
    await expect(page.getByRole("alert")).toContainText("응답 형식 오류");
    await expect(
      page.getByRole("heading", { name: "회의 앞뒤", exact: true }),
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
    await expect(page.getByRole("alert")).toContainText("형식 오류");
    await page.getByRole("button", { name: "저장", exact: true }).click();
    await expect.poll(() => puts.length).toBe(1);
    expect(puts[0].nodes.find((n) => n.id === "notes").params.actions).toEqual([
      "send_email",
    ]);
  });
});
