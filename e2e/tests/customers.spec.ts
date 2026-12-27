import { randomBytes, randomInt } from "node:crypto";
import { expect, test } from "@playwright/test";
import {
  apiLogin,
  cancelOrderByIdIfActive,
  deleteCustomerById,
  E2E_ACCOUNTS,
  E2E_API_URL,
  E2E_CUSTOMERS,
  isPositiveSafeId,
  parsePositiveSafeId,
  SKIP_UNPROVISIONED_REASON,
} from "./helpers/e2e";

function generateSyntheticPhone(): string {
  // Exact 10-digit synthetic number using Node CSPRNG (100M possibilities, no timestamp wrap).
  const suffix = String(randomInt(0, 100_000_000)).padStart(8, "0");
  return `98${suffix}`;
}

test.describe("Customers and order linking", () => {
  test.skip(true, SKIP_UNPROVISIONED_REASON);

  test("creates a synthetic customer and links it to an active order", async ({ request }) => {
    const cashier = await apiLogin(request, E2E_ACCOUNTS.alphaCashier.email);
    const syntheticPhone = generateSyntheticPhone();
    const syntheticEmail = `e2e.guest.${Date.now()}.${randomBytes(6).toString("hex")}@e2e.local`;
    let customerId: number | null = null;
    let orderId: number | null = null;
    let hasTestError = false;

    try {
      const created = await request.post(`${E2E_API_URL}/api/v1/customers`, {
        headers: cashier.headers,
        data: {
          name: `E2E Walk-in Guest ${syntheticPhone.slice(-6)}`,
          phone: syntheticPhone,
          email: syntheticEmail,
        },
      });
      expect(created.status()).toBe(201);
      const createdBody: unknown = await created.json();
      const verifiedCustomerId = parsePositiveSafeId(createdBody, "customer");
      customerId = verifiedCustomerId;

      const orderRes = await request.post(`${E2E_API_URL}/api/v1/orders`, {
        headers: cashier.headers,
        data: { order_type: "parcel" },
      });
      expect(orderRes.status()).toBe(201);
      const orderBody: unknown = await orderRes.json();
      const verifiedOrderId = parsePositiveSafeId(orderBody, "order");
      orderId = verifiedOrderId;

      const linked = await request.patch(`${E2E_API_URL}/api/v1/orders/${verifiedOrderId}`, {
        headers: cashier.headers,
        data: { customer_id: verifiedCustomerId },
      });
      expect(linked.ok()).toBeTruthy();
      expect(((await linked.json()) as { customer_id: number }).customer_id).toBe(verifiedCustomerId);
    } catch (error) {
      hasTestError = true;
      throw error;
    } finally {
      const cleanupErrors: string[] = [];

      if (isPositiveSafeId(orderId)) {
        try {
          await cancelOrderByIdIfActive(request, cashier.headers, orderId, { throwOnError: true });
        } catch (cleanupError) {
          cleanupErrors.push(cleanupError instanceof Error ? cleanupError.message : String(cleanupError));
        }
      }

      if (isPositiveSafeId(customerId)) {
        try {
          // CustomersController#destroy is authorized for cashier and safely nullifies orders.customer_id.
          await deleteCustomerById(request, cashier.headers, customerId);
        } catch (cleanupError) {
          cleanupErrors.push(cleanupError instanceof Error ? cleanupError.message : String(cleanupError));
        }
      }

      if (cleanupErrors.length > 0) {
        const message = `E2E cleanup failed: ${cleanupErrors.join("; ")}`;
        if (hasTestError) {
          console.error(`${message} (original test failure preserved)`);
        } else {
          throw new Error(message);
        }
      }
    }
  });

  test("looks up seeded Tenant A customer by phone", async ({ request }) => {
    const cashier = await apiLogin(request, E2E_ACCOUNTS.alphaCashier.email);
    const res = await request.get(`${E2E_API_URL}/api/v1/customers`, {
      headers: cashier.headers,
      params: { phone: E2E_CUSTOMERS.alpha.phone },
    });
    expect(res.ok()).toBeTruthy();
    const customer = (await res.json()) as { name: string };
    expect(customer.name).toBe(E2E_CUSTOMERS.alpha.name);
  });
});
