import test from "node:test";
import assert from "node:assert/strict";
import {
  CATEGORY_SALES_BASIS_LABEL,
  formatDateBasis,
  formatDiscountDisplay,
  normalizeReportView,
} from "./reports.ts";
import { MISSING_VALUE_DISPLAY } from "./billing.ts";

test("normalizeReportView handles legitimate empty reports with zero totals", () => {
  const view = normalizeReportView({
    date_range: { start_date: "2026-12-01", end_date: "2026-12-27", basis: "order_date" },
    metrics: {
      total_revenue: "0.00",
      total_orders: 0,
      total_tax: "0.00",
      total_discount: "0.00",
      total_service_charge: "0.00",
    },
    payment_modes: [],
    categories: [],
    category_sales_basis: "pre_discount_pre_tax_item_subtotal",
  });

  assert.ok(view);
  assert.equal(view.hasDateRange, true);
  assert.equal(view.dateRangeLabel, "Business order date (2026-12-01 to 2026-12-27)");
  assert.equal(view.totalRevenue, "₹0.00");
  assert.equal(view.totalOrders, "0");
  assert.equal(view.totalTax, "₹0.00");
  assert.equal(view.totalDiscount, "₹0.00");
  assert.equal(view.totalServiceCharge, "₹0.00");
  assert.equal(view.paymentModesAvailable, true);
  assert.equal(view.categoriesAvailable, true);
  assert.deepEqual(view.paymentModes, []);
  assert.deepEqual(view.categories, []);
  assert.equal(view.categoryBasisLabel, CATEGORY_SALES_BASIS_LABEL);
  assert.deepEqual(view.missingSections, []);
});

test("normalizeReportView never invents zero financial totals for missing sections", () => {
  const view = normalizeReportView({});
  assert.ok(view);
  assert.equal(view.hasDateRange, false);
  assert.equal(view.dateRangeLabel, MISSING_VALUE_DISPLAY);
  assert.equal(view.totalRevenue, MISSING_VALUE_DISPLAY);
  assert.equal(view.totalOrders, MISSING_VALUE_DISPLAY);
  assert.equal(view.totalTax, MISSING_VALUE_DISPLAY);
  assert.equal(view.totalDiscount, MISSING_VALUE_DISPLAY);
  assert.equal(view.totalServiceCharge, MISSING_VALUE_DISPLAY);
  assert.equal(view.paymentModesAvailable, false);
  assert.equal(view.categoriesAvailable, false);
  assert.deepEqual(view.missingSections, [
    "date_range",
    "metrics",
    "payment_modes",
    "categories",
  ]);
});

test("formatDiscountDisplay and formatDateBasis stay consistent across dashboard and reports", () => {
  assert.equal(formatDiscountDisplay("50.00"), "-₹50.00");
  assert.equal(formatDiscountDisplay("0.00"), "₹0.00");
  assert.equal(formatDiscountDisplay(null), MISSING_VALUE_DISPLAY);
  assert.equal(formatDateBasis("order_date"), "Business order date");
  assert.equal(formatDateBasis("paid_at"), "paid_at");
  assert.equal(formatDateBasis(undefined), MISSING_VALUE_DISPLAY);
});
