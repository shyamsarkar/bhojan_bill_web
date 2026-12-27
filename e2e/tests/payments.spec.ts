import { expect, test } from "@playwright/test";
import { apiLogin, E2E_ACCOUNTS, E2E_API_URL, SKIP_UNPROVISIONED_REASON } from "./helpers/e2e";

test.describe("Payments and finalized-order immutability", () => {
  test.skip(true, SKIP_UNPROVISIONED_REASON);

  for (const mode of ["cash", "upi", "card", "mixed", "nc"] as const) {
    test(`completes payment with mode "${mode}" and blocks duplicate payment/mutation`, async ({ request }) => {
      const cashier = await apiLogin(request, E2E_ACCOUNTS.alphaCashier.email);
      const prodsRes = await request.get(`${E2E_API_URL}/api/v1/products`, { headers: cashier.headers });
      const product = ((await prodsRes.json()) as { id: number }[])[0];

      const orderRes = await request.post(`${E2E_API_URL}/api/v1/orders`, {
        headers: cashier.headers,
        data: { order_type: "parcel" },
      });
      const order = (await orderRes.json()) as { id: number };

      await request.post(`${E2E_API_URL}/api/v1/order_items`, {
        headers: cashier.headers,
        data: { order_id: order.id, order_item: { product_id: product.id, quantity: 1 } },
      });

      const payRes = await request.post(`${E2E_API_URL}/api/v1/orders/${order.id}/pay`, {
        headers: cashier.headers,
        data: { payment_mode: mode },
      });
      expect(payRes.ok()).toBeTruthy();
      const paid = (await payRes.json()) as { status: string; payment_mode: string; paid_at: string | null };
      expect(paid.status).toBe("completed");
      expect(paid.payment_mode).toBe(mode);
      expect(paid.paid_at).not.toBeNull();

      const duplicate = await request.post(`${E2E_API_URL}/api/v1/orders/${order.id}/pay`, {
        headers: cashier.headers,
        data: { payment_mode: "cash" },
      });
      expect(duplicate.status()).toBe(422);

      const mutate = await request.patch(`${E2E_API_URL}/api/v1/orders/${order.id}`, {
        headers: cashier.headers,
        data: { discount: "10.00" },
      });
      expect(mutate.status()).toBe(422);
    });
  }
});

// Deferred features (NOT tested as implemented — see e2e/TEST_PLAN.md):
// - Split-tender amounts for "mixed" mode.
// - Underpayment / non-cash overpayment server enforcement.
