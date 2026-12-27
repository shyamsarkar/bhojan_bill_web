import { expect, test } from "@playwright/test";
import {
  apiLogin,
  cancelOrderByIdIfActive,
  cancelTableOrderIfPresent,
  E2E_ACCOUNTS,
  E2E_API_URL,
  isPositiveSafeId,
  parsePositiveSafeId,
  SKIP_UNPROVISIONED_REASON,
  uiLogin,
} from "./helpers/e2e";

test.describe("Orders, KOT, fixed monetary billing, and charge-save safety", () => {
  test.skip(true, SKIP_UNPROVISIONED_REASON);

  test("fixed discount and service charge display percentage helpers and reject invalid discount", async ({ page, request }) => {
    const cashier = await apiLogin(request, E2E_ACCOUNTS.alphaCashier.email);
    await cancelTableOrderIfPresent(request, cashier.headers, "Table 1");

    try {
      await uiLogin(page, E2E_ACCOUNTS.alphaCashier.email);
      await page.goto("/orders");
      await page.getByText("Table 1").click();
      await page.getByText("Paneer Tikka").click();

      const discountInput = page.getByLabel("Discount amount in INR");
      const serviceInput = page.getByLabel("Service charge amount in INR");

      await discountInput.fill("9999");
      await expect(page.getByText(/cannot exceed subtotal/i)).toBeVisible();
      await expect(page.getByRole("button", { name: /Checkout/i })).toBeDisabled();

      await discountInput.fill("50");
      await serviceInput.fill("25");
      await expect(page.getByText(/20% of/i)).toBeVisible();
      await expect(page.getByText(/10% of/i)).toBeVisible();
    } finally {
      await cancelTableOrderIfPresent(request, cashier.headers, "Table 1");
    }
  });

  test("takeaway orders display accurate aggregated item_count", async ({ request, page }) => {
    const cashier = await apiLogin(request, E2E_ACCOUNTS.alphaCashier.email);
    let orderId: number | null = null;
    let hasTestError = false;

    try {
      const orderRes = await request.post(`${E2E_API_URL}/api/v1/orders`, {
        headers: cashier.headers,
        data: { order_type: "parcel" },
      });
      expect(orderRes.status()).toBe(201);
      const createdOrderId = parsePositiveSafeId(await orderRes.json(), "order");
      orderId = createdOrderId;

      const listRes = await request.get(`${E2E_API_URL}/api/v1/orders`, {
        headers: cashier.headers,
        params: { status: "draft", order_type: "parcel" },
      });
      const rows = (await listRes.json()) as { id: number; item_count: number; order_items?: unknown }[];
      const match = rows.find((row) => row.id === createdOrderId);
      expect(match?.item_count).toBe(0);
      expect(match?.order_items).toBeUndefined();

      await uiLogin(page, E2E_ACCOUNTS.alphaCashier.email);
      await page.goto("/orders");
      await page.getByRole("button", { name: /Takeaway/i }).click();

      const orderCard = page
        .locator(".MuiCardContent-root")
        .filter({ has: page.getByRole("heading", { name: `Order #${createdOrderId}`, exact: true }) });
      await expect(orderCard).toBeVisible();
      await expect(orderCard.getByText("Items: 0", { exact: true })).toBeVisible();
    } catch (error) {
      hasTestError = true;
      throw error;
    } finally {
      if (isPositiveSafeId(orderId)) {
        try {
          await cancelOrderByIdIfActive(request, cashier.headers, orderId, { throwOnError: true });
        } catch (cleanupError) {
          const message = `E2E cleanup failed: ${cleanupError instanceof Error ? cleanupError.message : String(cleanupError)}`;
          if (hasTestError) {
            console.error(`${message} (original test failure preserved)`);
          } else {
            throw new Error(message);
          }
        }
      }
    }
  });

  test("sent items are immutable after KOT and must use cancellation workflow", async ({ request }) => {
    const cashier = await apiLogin(request, E2E_ACCOUNTS.alphaCashier.email);
    let orderId: number | null = null;

    try {
      const prodsRes = await request.get(`${E2E_API_URL}/api/v1/products`, { headers: cashier.headers });
      const product = ((await prodsRes.json()) as { id: number }[])[0];

      const orderRes = await request.post(`${E2E_API_URL}/api/v1/orders`, {
        headers: cashier.headers,
        data: { order_type: "parcel" },
      });
      const order = (await orderRes.json()) as { id: number };
      orderId = order.id;

      const addRes = await request.post(`${E2E_API_URL}/api/v1/order_items`, {
        headers: cashier.headers,
        data: { order_id: order.id, order_item: { product_id: product.id, quantity: 2 } },
      });
      const item = (await addRes.json()) as { id: number };

      const kotRes = await request.post(`${E2E_API_URL}/api/v1/orders/${order.id}/kot`, {
        headers: cashier.headers,
      });
      expect(kotRes.ok()).toBeTruthy();

      const mutateRes = await request.patch(`${E2E_API_URL}/api/v1/order_items/${item.id}`, {
        headers: cashier.headers,
        data: { quantity: 1 },
      });
      expect(mutateRes.status()).toBe(422);

      const cancelRes = await request.post(`${E2E_API_URL}/api/v1/order_items/${item.id}/cancel`, {
        headers: cashier.headers,
        data: { quantity: 1, reason: "E2E test cancellation" },
      });
      expect(cancelRes.ok()).toBeTruthy();
    } finally {
      await cancelOrderByIdIfActive(request, cashier.headers, orderId);
    }
  });

  test("rapid charge edits persist latest value before checkout and navigation", async ({ page, request }) => {
    const cashier = await apiLogin(request, E2E_ACCOUNTS.alphaCashier.email);
    await cancelTableOrderIfPresent(request, cashier.headers, "Table 2");

    try {
      await uiLogin(page, E2E_ACCOUNTS.alphaCashier.email);
      await page.goto("/orders");
      await page.getByText("Table 2").click();
      await page.getByText("Paneer Tikka").click();

      const discountInput = page.getByLabel("Discount amount in INR");
      await discountInput.fill("100");
      await discountInput.fill("50");
      await discountInput.fill("20");
      await page.getByRole("button", { name: /Checkout/i }).click();
      await expect(page.getByText(/RECEIPT PREVIEW/i)).toBeVisible();
      await expect(page.getByText(/-₹20\.00/)).toBeVisible();
    } finally {
      await cancelTableOrderIfPresent(request, cashier.headers, "Table 2");
    }
  });
});
