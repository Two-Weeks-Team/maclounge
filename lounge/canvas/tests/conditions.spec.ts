import { test, expect } from "@playwright/test";
import { evaluate } from "../expression";
import { readFileSync } from "node:fs";
const fixtures = JSON.parse(
  readFileSync("../fixtures/conditions.json", "utf8"),
);
test("condition preview matches all 200 examples", () => {
  expect(fixtures.length).toBe(200);
  for (const [env, _, tree, value] of fixtures)
    expect(evaluate(tree, env)).toEqual(value);
});
