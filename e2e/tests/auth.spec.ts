import { expect, test } from "@playwright/test";
import {
  apiLogin,
  E2E_ACCOUNTS,
  E2E_API_URL,
  SKIP_UNPROVISIONED_REASON,
  uiLogin,
} from "./helpers/e2e";

test.describe("Authentication and authorization", () => {
  test.skip(true, SKIP_UNPROVISIONED_REASON);

  test("owner can log in, open profile dropdown, log out, and lose protected access", async ({ page }) => {
    await uiLogin(page, E2E_ACCOUNTS.alphaOwner.email);
    await expect(page).not.toHaveURL(/\/login/);

    // Sidebar renders the profile trigger button with title="${displayName} (${roleName})".
    const profileTrigger = page.locator('button[title*="(Owner)"]');
    await expect(profileTrigger).toBeVisible();
    await profileTrigger.click();

    // ProfileDropdown exposes the Logout button once opened.
    const logoutButton = page.getByRole("button", { name: /^Logout$/i });
    await expect(logoutButton).toBeVisible();
    await logoutButton.click();

    await expect(page).toHaveURL(/\/login/);
    await page.goto("/orders");
    await expect(page).toHaveURL(/\/login/);
  });

  test("invalid credentials are rejected with HTTP 401", async ({ request }) => {
    const res = await request.post(`${E2E_API_URL}/users/sign_in`, {
      data: { user: { email: E2E_ACCOUNTS.alphaOwner.email, password: "wrong-password" } },
    });
    expect(res.status()).toBe(401);
  });

  test("unauthenticated access redirects to login and API returns 401", async ({ page, request }) => {
    await page.goto("/orders");
    await expect(page).toHaveURL(/\/login/);

    const res = await request.get(`${E2E_API_URL}/api/v1/orders`);
    expect(res.status()).toBe(401);
  });

  test("waiter role cannot read reports or mutate restaurant settings", async ({ request }) => {
    const waiter = await apiLogin(request, E2E_ACCOUNTS.alphaWaiter.email);

    const reportsRes = await request.get(`${E2E_API_URL}/api/v1/reports`, {
      headers: waiter.headers,
    });
    expect(reportsRes.status()).toBe(403);

    const settingsRes = await request.patch(`${E2E_API_URL}/api/v1/restaurant_infos/1`, {
      headers: waiter.headers,
      data: { gst_applicable: false },
    });
    expect(settingsRes.status()).toBe(403);
  });
});
