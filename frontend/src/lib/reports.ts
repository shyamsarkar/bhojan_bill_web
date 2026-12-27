import type { ReportData } from "../services/api.service.ts";
import { formatINR, MISSING_VALUE_DISPLAY, parseDecimal } from "./billing.ts";

export const CATEGORY_SALES_BASIS_LABEL =
  "Pre-discount, pre-service-charge, and pre-tax item subtotals (may differ from net revenue).";

export const ORDER_DATE_BASIS_LABEL = "Business order date";

export interface NormalizedReportView {
  hasDateRange: boolean;
  dateRangeLabel: string;
  totalRevenue: string;
  totalOrders: string;
  totalTax: string;
  totalDiscount: string;
  totalServiceCharge: string;
  paymentModes: { mode: string; revenue: string }[];
  categories: { category: string; gross_sales: string }[];
  paymentModesAvailable: boolean;
  categoriesAvailable: boolean;
  categoryBasisLabel: string;
  missingSections: string[];
}

export function formatDateBasis(basis?: string | null): string {
  if (!basis || !basis.trim()) return MISSING_VALUE_DISPLAY;
  return basis === "order_date" ? ORDER_DATE_BASIS_LABEL : basis;
}

export function formatCategorySalesBasis(basis?: string | null): string {
  if (!basis || !basis.trim()) return CATEGORY_SALES_BASIS_LABEL;
  return basis === "pre_discount_pre_tax_item_subtotal" ? CATEGORY_SALES_BASIS_LABEL : basis;
}

export function formatDiscountDisplay(value: string | number | null | undefined): string {
  const parsed = parseDecimal(value);
  if (parsed === null) return MISSING_VALUE_DISPLAY;
  if (parsed > 0) return `-${formatINR(value)}`;
  return formatINR(value);
}

/**
 * Safely normalize a potentially incomplete ReportData payload for display
 * without inventing zero financial values for missing sections or fields.
 */
export function normalizeReportView(report: ReportData | null | undefined): NormalizedReportView | null {
  if (!report || typeof report !== "object") return null;

  const missingSections: string[] = [];
  const hasDateRange = Boolean(
    report.date_range && report.date_range.start_date && report.date_range.end_date
  );
  if (!hasDateRange) missingSections.push("date_range");

  const metrics = report.metrics;
  if (!metrics) missingSections.push("metrics");

  const paymentModesAvailable = Array.isArray(report.payment_modes);
  if (!paymentModesAvailable) missingSections.push("payment_modes");

  const categoriesAvailable = Array.isArray(report.categories);
  if (!categoriesAvailable) missingSections.push("categories");

  const totalOrdersValue = metrics?.total_orders;
  const totalOrders =
    typeof totalOrdersValue === "number" && Number.isFinite(totalOrdersValue)
      ? String(totalOrdersValue)
      : MISSING_VALUE_DISPLAY;

  const basisLabel = formatDateBasis(report.date_range?.basis);
  const dateRangeLabel = hasDateRange
    ? `${basisLabel} (${report.date_range!.start_date} to ${report.date_range!.end_date})`
    : MISSING_VALUE_DISPLAY;

  return {
    hasDateRange,
    dateRangeLabel,
    totalRevenue: formatINR(metrics?.total_revenue),
    totalOrders,
    totalTax: formatINR(metrics?.total_tax),
    totalDiscount: formatDiscountDisplay(metrics?.total_discount),
    totalServiceCharge: formatINR(metrics?.total_service_charge),
    paymentModes: paymentModesAvailable ? report.payment_modes! : [],
    categories: categoriesAvailable ? report.categories! : [],
    paymentModesAvailable,
    categoriesAvailable,
    categoryBasisLabel: formatCategorySalesBasis(report.category_sales_basis),
    missingSections,
  };
}
