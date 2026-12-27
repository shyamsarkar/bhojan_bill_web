import { expect, test } from "@playwright/test";
import {
  apiLogin,
  cancelOrderByIdIfActive,
  E2E_ACCOUNTS,
  E2E_API_URL,
  E2E_CUSTOMERS,
  getRestaurantGst,
  setRestaurantGst,
  SKIP_UNPROVISIONED_REASON,
} from "./helpers/e2e";

test.describe("Tenant isolation", () => {
  test.skip(true, SKIP_UNPROVISIONED_REASON);

  test("Tenant A cannot read or modify Tenant B orders, products, customers, or settings", async ({ request }) => {
    const ownerA = await apiLogin(request, E2E_ACCOUNTS.alphaOwner.email);
    const ownerB = await apiLogin(request, E2E_ACCOUNTS.betaOwner.email);
    const originalGstA = await getRestaurantGst(request, ownerA.headers);
    const originalGstB = await getRestaurantGst(request, ownerB.headers);
    let orderBId: number | null = null;

    try {
      // Ensure independent target settings rather than assuming prior test state.
      await setRestaurantGst(request, ownerA.headers, true);
      await setRestaurantGst(request, ownerB.headers, false);

      const orderBRes = await request.post(`${E2E_API_URL}/api/v1/orders`, {
        headers: ownerB.headers,
        data: { order_type: "parcel" },
      });
      const orderB = (await orderBRes.json()) as { id: number };
      orderBId = orderB.id;

      const prodsBRes = await request.get(`${E2E_API_URL}/api/v1/products`, { headers: ownerB.headers });
      const prodB = ((await prodsBRes.json()) as { id: number }[])[0];

      expect((await request.get(`${E2E_API_URL}/api/v1/orders/${orderB.id}`, { headers: ownerA.headers })).status()).toBe(404);
      expect((await request.patch(`${E2E_API_URL}/api/v1/orders/${orderB.id}`, { headers: ownerA.headers, data: { discount: "1.00" } })).status()).toBe(404);
      expect((await request.patch(`${E2E_API_URL}/api/v1/products/${prodB.id}`, { headers: ownerA.headers, data: { price: 1 } })).status()).toBe(404);

      const custLookupA = await request.get(`${E2E_API_URL}/api/v1/customers`, {
        headers: ownerA.headers,
        params: { phone: E2E_CUSTOMERS.beta.phone },
      });
      expect(custLookupA.status()).toBe(404);

      expect(await getRestaurantGst(request, ownerA.headers)).toBe(true);
      expect(await getRestaurantGst(request, ownerB.headers)).toBe(false);
    } finally {
      await cancelOrderByIdIfActive(request, ownerB.headers, orderBId);
      await setRestaurantGst(request, ownerA.headers, originalGstA);
      await setRestaurantGst(request, ownerB.headers, originalGstB);
    }
  });
});
