import { expect, test } from "@playwright/test";
import {
  apiLogin,
  cancelOrderByIdIfActive,
  E2E_ACCOUNTS,
  E2E_API_URL,
  getRestaurantGst,
  setRestaurantGst,
  SKIP_UNPROVISIONED_REASON,
  uiLogin,
} from "./helpers/e2e";

test.describe("Restaurant settings and GST snapshot", () => {
  test.skip(true, SKIP_UNPROVISIONED_REASON);

  test("owner can toggle GST applicable, persist across reload, and restore original value", async ({ page, request }) => {
    const owner = await apiLogin(request, E2E_ACCOUNTS.alphaOwner.email);
    const originalGst = await getRestaurantGst(request, owner.headers);

    try {
      await uiLogin(page, E2E_ACCOUNTS.alphaOwner.email);
      await page.goto("/settings");

      const toggle = page.getByRole("checkbox", { name: /GST Applicable/i });
      if (originalGst) {
        await expect(toggle).toBeChecked();
      } else {
        await expect(toggle).not.toBeChecked();
      }

      await toggle.click();
      await page.getByRole("button", { name: /Save Configuration/i }).click();
      await expect(page.getByText(/saved successfully/i)).toBeVisible();

      await page.reload();
      if (originalGst) {
        await expect(page.getByRole("checkbox", { name: /GST Applicable/i })).not.toBeChecked();
      } else {
        await expect(page.getByRole("checkbox", { name: /GST Applicable/i })).toBeChecked();
      }
    } finally {
      await setRestaurantGst(request, owner.headers, originalGst);
    }
  });

  test("cashier sees read-only restaurant settings", async ({ page }) => {
    await uiLogin(page, E2E_ACCOUNTS.alphaCashier.email);
    await page.goto("/settings");

    await expect(page.getByText(/read-only access/i)).toBeVisible();
    await expect(page.getByRole("checkbox", { name: /GST Applicable/i })).toBeDisabled();
  });

  test("failed settings save reverts GST toggle to last persisted value", async ({ page }) => {
    await uiLogin(page, E2E_ACCOUNTS.alphaOwner.email);
    await page.goto("/settings");

    await page.route("**/api/v1/restaurant_infos/*", (route) =>
      route.request().method() === "PATCH"
        ? route.fulfill({ status: 422, contentType: "application/json", body: JSON.stringify({ error: "Forced failure" }) })
        : route.continue()
    );

    const toggle = page.getByRole("checkbox", { name: /GST Applicable/i });
    const initial = await toggle.isChecked();
    await toggle.click();
    await page.getByRole("button", { name: /Save Configuration/i }).click();
    await expect(page.getByText(/Forced failure/i)).toBeVisible();
    expect(await toggle.isChecked()).toBe(initial);
  });

  test("existing order retains GST snapshot after restaurant GST setting changes", async ({ request }) => {
    const owner = await apiLogin(request, E2E_ACCOUNTS.alphaOwner.email);
    const originalGst = await getRestaurantGst(request, owner.headers);
    let order1Id: number | null = null;
    let order2Id: number | null = null;

    try {
      await setRestaurantGst(request, owner.headers, true);

      const created1 = await request.post(`${E2E_API_URL}/api/v1/orders`, {
        headers: owner.headers,
        data: { order_type: "parcel" },
      });
      expect(created1.status()).toBe(201);
      const order1 = (await created1.json()) as { id: number; gst_applicable: boolean };
      order1Id = order1.id;
      expect(order1.gst_applicable).toBe(true);

      await setRestaurantGst(request, owner.headers, false);

      const created2 = await request.post(`${E2E_API_URL}/api/v1/orders`, {
        headers: owner.headers,
        data: { order_type: "parcel" },
      });
      const order2 = (await created2.json()) as { id: number; gst_applicable: boolean };
      order2Id = order2.id;
      expect(order2.gst_applicable).toBe(false);

      const refetched1 = await request.get(`${E2E_API_URL}/api/v1/orders/${order1.id}`, {
        headers: owner.headers,
      });
      expect(((await refetched1.json()) as { gst_applicable: boolean }).gst_applicable).toBe(true);
    } finally {
      await cancelOrderByIdIfActive(request, owner.headers, order1Id);
      await cancelOrderByIdIfActive(request, owner.headers, order2Id);
      await setRestaurantGst(request, owner.headers, originalGst);
    }
  });
});
