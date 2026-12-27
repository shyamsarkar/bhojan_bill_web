import { defineConfig, devices } from "@playwright/test";

const ISOLATED_FRONTEND_URL = "http://127.0.0.1:5174";
const ISOLATED_API_URL = "http://127.0.0.1:3001";

const frontendUrl = (process.env.E2E_FRONTEND_URL || ISOLATED_FRONTEND_URL).replace(/\/+$/, "");
const apiUrl = (process.env.E2E_API_URL || ISOLATED_API_URL).replace(/\/+$/, "");

function assertIsolatedUrl(label: string, rawUrl: string, expectedOrigin: string, forbiddenPorts: string[]) {
  const parsed = new URL(rawUrl);
  if (parsed.origin !== expectedOrigin) {
    throw new Error(
      `Refusing non-isolated ${label} (${rawUrl}). Expected ${expectedOrigin}.`
    );
  }
  if (forbiddenPorts.includes(parsed.port)) {
    throw new Error(`Refusing development port ${parsed.port} for ${label}.`);
  }
}

assertIsolatedUrl("E2E_FRONTEND_URL", frontendUrl, ISOLATED_FRONTEND_URL, ["5173", "4173"]);
assertIsolatedUrl("E2E_API_URL", apiUrl, ISOLATED_API_URL, ["3000"]);

/**
 * Isolated Playwright E2E configuration.
 * - Intentionally defines NO `webServer` block so Rails, Vite, and PostgreSQL
 *   are never started automatically.
 * - Never targets normal development ports (3000 / 5173) or dev databases.
 */
export default defineConfig({
  testDir: "./tests",
  outputDir: "./test-results",
  fullyParallel: false,
  workers: 1,
  retries: 0,
  timeout: 30_000,
  expect: {
    timeout: 5_000,
  },
  reporter: [
    ["html", { outputFolder: "./playwright-report", open: "never" }],
    ["list"],
  ],
  use: {
    baseURL: frontendUrl,
    trace: "retain-on-failure",
    screenshot: "only-on-failure",
    video: "off",
  },
  projects: [
    {
      name: "chromium",
      use: { ...devices["Desktop Chrome"] },
    },
  ],
});
