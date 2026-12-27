import { expect, test } from "@playwright/test";
import {
  apiLogin,
  cancelOrderByIdIfActive,
  E2E_ACCOUNTS,
  E2E_API_URL,
  SKIP_UNPROVISIONED_REASON,
} from "./helpers/e2e";

test.describe("Products and menu management", () => {
  test.skip(true, SKIP_UNPROVISIONED_REASON);

  test("product creation requires unit and supports CRUD lifecycle", async ({ request }) => {
    const owner = await apiLogin(request, E2E_ACCOUNTS.alphaOwner.email);
    const catsRes = await request.get(`${E2E_API_URL}/api/v1/categories`, {
      headers: owner.headers,
    });
    const categories = (await catsRes.json()) as { id: number }[];
    const categoryId = categories[0].id;
    const dishName = `E2E Test Dish ${Date.now()}`;
    let productId: number | null = null;

    try {
      const missingUnit = await request.post(`${E2E_API_URL}/api/v1/products`, {
        headers: owner.headers,
        data: { name: `E2E Missing Unit ${Date.now()}`, price: 150, gst_rate: 5, category_id: categoryId, is_available: true },
      });
      expect(missingUnit.status()).toBe(422);

      const created = await request.post(`${E2E_API_URL}/api/v1/products`, {
        headers: owner.headers,
        data: { name: dishName, unit: "bowl", price: 150, gst_rate: 5, category_id: categoryId, is_available: true },
      });
      expect(created.status()).toBe(201);
      const product = (await created.json()) as { id: number };
      productId = product.id;

      const updated = await request.patch(`${E2E_API_URL}/api/v1/products/${product.id}`, {
        headers: owner.headers,
        data: { price: 175, is_available: false },
      });
      expect(updated.ok()).toBeTruthy();

      const deleted = await request.delete(`${E2E_API_URL}/api/v1/products/${product.id}`, {
        headers: owner.headers,
      });
      expect(deleted.status()).toBe(204);
      productId = null;
    } finally {
      if (productId !== null) {
        await request.delete(`${E2E_API_URL}/api/v1/products/${productId}`, { headers: owner.headers });
      }
    }
  });

  test("order item price is server-authoritative", async ({ request }) => {
    const owner = await apiLogin(request, E2E_ACCOUNTS.alphaOwner.email);
    let orderId: number | null = null;

    try {
      const prodsRes = await request.get(`${E2E_API_URL}/api/v1/products`, {
        headers: owner.headers,
      });
      const products = (await prodsRes.json()) as { id: number; price: string; is_available: boolean }[];
      const available = products.find((p) => p.is_available)!;

      const orderRes = await request.post(`${E2E_API_URL}/api/v1/orders`, {
        headers: owner.headers,
        data: { order_type: "parcel" },
      });
      const order = (await orderRes.json()) as { id: number };
      orderId = order.id;

      const addRes = await request.post(`${E2E_API_URL}/api/v1/order_items`, {
        headers: owner.headers,
        data: {
          order_id: order.id,
          order_item: { product_id: available.id, quantity: 1, price: 0.01 },
        },
      });
      expect(addRes.status()).toBe(201);
      const item = (await addRes.json()) as { price: string };
      expect(Number(item.price)).toBe(Number(available.price));
    } finally {
      await cancelOrderByIdIfActive(request, owner.headers, orderId);
    }
  });

  test("unavailable product cannot be added to an order", async ({ request }) => {
    const owner = await apiLogin(request, E2E_ACCOUNTS.alphaOwner.email);
    const catsRes = await request.get(`${E2E_API_URL}/api/v1/categories`, {
      headers: owner.headers,
    });
    const categoryId = ((await catsRes.json()) as { id: number }[])[0].id;
    let productId: number | null = null;
    let orderId: number | null = null;

    try {
      const prodRes = await request.post(`${E2E_API_URL}/api/v1/products`, {
        headers: owner.headers,
        data: {
          name: `E2E Unavailable Dish ${Date.now()}`,
          unit: "plate",
          price: 120,
          gst_rate: 5,
          category_id: categoryId,
          is_available: false,
        },
      });
      expect(prodRes.status()).toBe(201);
      productId = ((await prodRes.json()) as { id: number }).id;

      const orderRes = await request.post(`${E2E_API_URL}/api/v1/orders`, {
        headers: owner.headers,
        data: { order_type: "parcel" },
      });
      expect(orderRes.status()).toBe(201);
      orderId = ((await orderRes.json()) as { id: number }).id;

      const addRes = await request.post(`${E2E_API_URL}/api/v1/order_items`, {
        headers: owner.headers,
        data: { order_id: orderId, order_item: { product_id: productId, quantity: 1 } },
      });
      expect(addRes.status()).toBe(422);
    } finally {
      await cancelOrderByIdIfActive(request, owner.headers, orderId);
      if (productId !== null) {
        await request.delete(`${E2E_API_URL}/api/v1/products/${productId}`, { headers: owner.headers });
      }
    }
  });
});
