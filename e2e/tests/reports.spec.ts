import { expect, test } from "@playwright/test";
import { apiLogin, E2E_ACCOUNTS, E2E_API_URL, SKIP_UNPROVISIONED_REASON, uiLogin } from "./helpers/e2e";

test.describe("Reports and dashboard", () => {
  test.skip(true, SKIP_UNPROVISIONED_REASON);

  test("reports API returns business-date basis, service charges, and category gross sales", async ({ request }) => {
    const owner = await apiLogin(request, E2E_ACCOUNTS.alphaOwner.email);
    const res = await request.get(`${E2E_API_URL}/api/v1/reports`, {
      headers: owner.headers,
    });
    expect(res.ok()).toBeTruthy();
    const body = (await res.json()) as {
      date_range: { basis: string };
      metrics: { total_service_charge: string; total_revenue: string };
      category_sales_basis: string;
      categories: { category: string; gross_sales: string }[];
    };

    expect(body.date_range.basis).toBe("order_date");
    expect(body.category_sales_basis).toBe("pre_discount_pre_tax_item_subtotal");
    expect(body.metrics.total_service_charge).toMatch(/^\d+\.\d{2}$/);
    expect(body.metrics.total_revenue).toMatch(/^\d+\.\d{2}$/);
    expect(Array.isArray(body.categories)).toBe(true);
  });

  test("reports page renders empty/incomplete sections without fabricating zeros", async ({ page }) => {
    await uiLogin(page, E2E_ACCOUNTS.alphaOwner.email);
    await page.route("**/api/v1/reports*", (route) =>
      route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify({}) })
    );
    await page.goto("/reports");
    await expect(page.getByText(/Incomplete report response/i)).toBeVisible();
  });
});
