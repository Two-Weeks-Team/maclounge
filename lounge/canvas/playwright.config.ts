import { defineConfig } from "@playwright/test";

// One worker: every spec talks to the same host, and the editor spec changes its flows.
export default defineConfig({ testDir: "tests", workers: 1 });
