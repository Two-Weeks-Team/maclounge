import { defineConfig } from "@playwright/test";

// One worker: every spec talks to the same host, and the editor spec changes its flows. A *.solo.spec.ts file needs a
// host of its own (it decides the proposal the others read) and runs only when named, from check.sh.
export default defineConfig({
  testDir: "tests",
  workers: 1,
  testIgnore: process.env.LOUNGE_SOLO ? [] : ["**/*.solo.spec.ts"],
});
