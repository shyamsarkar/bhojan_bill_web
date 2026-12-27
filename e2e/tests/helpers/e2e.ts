import { expect, type APIRequestContext, type Page } from "@playwright/test";

export const E2E_FRONTEND_URL = "http://127.0.0.1:5174";
export const E2E_API_URL = "http://127.0.0.1:3001";

/**
 * Synthetic local-only credentials matching backend/script/e2e_seed.rb.
 * Never reuse real user, customer, or business credentials.
 */
export const E2E_SYNTHETIC_PASSWORD = "E2eTestPass!2026";

export const E2E_ACCOUNTS = {
  alphaOwner: { email: "owner.a@e2e.local", role: "owner", tenantName: "E2E Bistro Alpha" },
  alphaAdmin: { email: "admin.a@e2e.local", role: "admin", tenantName: "E2E Bistro Alpha" },
  alphaManager: { email: "manager.a@e2e.local", role: "manager", tenantName: "E2E Bistro Alpha" },
  alphaCashier: { email: "cashier.a@e2e.local", role: "cashier", tenantName: "E2E Bistro Alpha" },
  alphaWaiter: { email: "waiter.a@e2e.local", role: "waiter", tenantName: "E2E Bistro Alpha" },
  betaOwner: { email: "owner.b@e2e.local", role: "owner", tenantName: "E2E Kitchen Beta" },
  betaCashier: { email: "cashier.b@e2e.local", role: "cashier", tenantName: "E2E Kitchen Beta" },
} as const;

export const E2E_CUSTOMERS = {
  alpha: { name: "E2E Customer Alpha", phone: "9000001001" },
  beta: { name: "E2E Customer Beta", phone: "9000002001" },
} as const;

export const SKIP_UNPROVISIONED_REASON =
  "Scaffolding only (Phase 2.5.1.2): requires provisioned isolated E2E DB, Rails API on 127.0.0.1:3001, Vite on 127.0.0.1:5174, and installed Playwright Chromium (Phase 2.5.2+).";

export interface AuthSession {
  accessToken: string;
  tenantId: string;
  role: string;
  headers: Record<string, string>;
}

export async function apiLogin(
  request: APIRequestContext,
  email: string,
  password = E2E_SYNTHETIC_PASSWORD,
  tenantId?: string | number
): Promise<AuthSession> {
  const response = await request.post(`${E2E_API_URL}/users/sign_in`, {
    data: {
      user: {
        email,
        password,
        ...(tenantId ? { tenant_id: tenantId } : {}),
      },
    },
  });
  if (!response.ok()) {
    throw new Error(`E2E login failed for ${email}: HTTP ${response.status()}`);
  }
  const body = (await response.json()) as {
    access_token: string;
    tenant: { id: number | string };
    membership: { role: string };
  };
  const resolvedTenantId = String(body.tenant.id);
  return {
    accessToken: body.access_token,
    tenantId: resolvedTenantId,
    role: body.membership.role,
    headers: {
      Authorization: `Bearer ${body.access_token}`,
      "X-Tenant-ID": resolvedTenantId,
      "Content-Type": "application/json",
    },
  };
}

/**
 * Performs UI login and waits deterministically for:
 * 1. The POST /users/sign_in network response (HTTP 200).
 * 2. Navigation away from /login.
 * 3. Persisted auth accessToken in localStorage before returning.
 */
export async function uiLogin(
  page: Page,
  email: string,
  password = E2E_SYNTHETIC_PASSWORD
): Promise<void> {
  await page.goto("/login");
  await page.getByLabel(/email/i).fill(email);
  await page.getByLabel(/password/i).fill(password);

  const signInResponsePromise = page.waitForResponse(
    (res) => res.url().endsWith("/users/sign_in") && res.request().method() === "POST"
  );
  await page.getByRole("button", { name: /^login$/i }).click();

  const signInResponse = await signInResponsePromise;
  expect(signInResponse.status()).toBe(200);
  await expect(page).not.toHaveURL(/\/login/);
  await page.waitForFunction(() => {
    const raw = window.localStorage.getItem("auth");
    if (!raw) return false;
    try {
      const parsed = JSON.parse(raw) as { state?: { accessToken?: string | null } };
      return Boolean(parsed?.state?.accessToken);
    } catch {
      return false;
    }
  });
}

/**
 * Safely cancel any active/draft order on a synthetic E2E table so repeated
 * test runs start with free tables without broad DB truncation or deletes.
 */
export async function cancelTableOrderIfPresent(
  request: APIRequestContext,
  headers: Record<string, string>,
  tableName: string
): Promise<void> {
  const tablesRes = await request.get(`${E2E_API_URL}/api/v1/dining_tables`, { headers });
  if (!tablesRes.ok()) return;
  const tables = (await tablesRes.json()) as { id: number; name: string; current_order_id: number | null }[];
  const table = tables.find((t) => t.name === tableName);
  if (!table?.current_order_id) return;

  await request.post(`${E2E_API_URL}/api/v1/orders/${table.current_order_id}/cancel`, {
    headers,
    data: { reason: "E2E fixture cleanup" },
  });
}

export function isPositiveSafeId(id: unknown): id is number {
  return typeof id === "number" && Number.isSafeInteger(id) && id > 0;
}

export function parsePositiveSafeId(payload: unknown, resourceName: string): number {
  if (payload !== null && typeof payload === "object" && "id" in payload) {
    const id = (payload as { id?: unknown }).id;
    if (isPositiveSafeId(id)) {
      return id;
    }
  }
  throw new Error(`Invalid ${resourceName} response: expected a positive safe integer id.`);
}

export async function cancelOrderByIdIfActive(
  request: APIRequestContext,
  headers: Record<string, string>,
  orderId: number | null | undefined,
  options?: { throwOnError?: boolean }
): Promise<void> {
  if (!isPositiveSafeId(orderId)) return;
  const response = await request.post(`${E2E_API_URL}/api/v1/orders/${orderId}/cancel`, {
    headers,
    data: { reason: "E2E fixture cleanup" },
  });
  if (options?.throwOnError && !response.ok()) {
    throw new Error(`cancel order #${orderId} returned HTTP ${response.status()}`);
  }
}

export async function deleteCustomerById(
  request: APIRequestContext,
  headers: Record<string, string>,
  customerId: number | null | undefined
): Promise<void> {
  if (!isPositiveSafeId(customerId)) return;
  const response = await request.delete(`${E2E_API_URL}/api/v1/customers/${customerId}`, {
    headers,
  });
  if (!response.ok()) {
    throw new Error(`delete customer #${customerId} returned HTTP ${response.status()}`);
  }
}

export async function getRestaurantGst(
  request: APIRequestContext,
  headers: Record<string, string>
): Promise<boolean> {
  const res = await request.get(`${E2E_API_URL}/api/v1/restaurant_infos/1`, { headers });
  if (!res.ok()) {
    throw new Error(`Failed to fetch restaurant info: HTTP ${res.status()}`);
  }
  const info = (await res.json()) as { gst_applicable: boolean };
  return Boolean(info.gst_applicable);
}

export async function setRestaurantGst(
  request: APIRequestContext,
  headers: Record<string, string>,
  gstApplicable: boolean
): Promise<void> {
  const res = await request.patch(`${E2E_API_URL}/api/v1/restaurant_infos/1`, {
    headers,
    data: { gst_applicable: gstApplicable },
  });
  if (!res.ok()) {
    throw new Error(`Failed to update restaurant GST setting: HTTP ${res.status()}`);
  }
}
