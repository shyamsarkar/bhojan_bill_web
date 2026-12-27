# Bhojan Bill Web — E2E Test Plan (Phase 2.5.1)

> **Status:** Scaffolding hardened (Phase 2.5.1.2). **No browser tests have been executed yet.** Every spec in `e2e/tests/` is intentionally skipped until an approved later phase provisions the isolated E2E database, starts Rails/Vite on the dedicated ports, and installs Playwright Chromium.

## Isolated Test Topology

- **Rails API:** `http://127.0.0.1:3001` (`RAILS_ENV=test`, `BHOJAN_BILL_E2E_MODE=1`, `PORT=3001`, `CORS_ORIGINS=http://127.0.0.1:5174`, `DB_NAME_PSQL=bhojan_bill_e2e_<run_id>`)
- **Vite Frontend:** `http://127.0.0.1:5174` (`VITE_API_BASE_URL=http://127.0.0.1:3001`)
- **Database:** `bhojan_bill_e2e_<run_id>_test` (no `_test`/`_prod` suffix on `DB_NAME_PSQL`; `DATABASE_URL` rejected unless matching)
- **Startup Guard:** Enforced in `cors.rb`, `e2e_safety_guard.rb`, and `config.ru` (covers `rails s`, `puma`, and `rackup`).
- **Bootstrap:** `backend/script/e2e_seed.rb` wraps each tenant fixture in an `ActiveRecord::Base.transaction`, restores deterministic synthetic password/profile attributes inside the verified isolated E2E DB, and never deletes/truncates records.
- **Cleanup:** Specs restore `gst_applicable`, cancel created test orders, and delete unreferenced test products inside `finally` blocks (no broad DB cleanup).
- **Synthetic Tenants:**
  - `E2E Bistro Alpha` — `gst_applicable: true` initially; accounts for `owner`, `admin`, `manager`, `cashier`, `waiter`
  - `E2E Kitchen Beta` — `gst_applicable: false`; accounts for `owner`, `cashier`

## Planned Test Coverage

### 1. Authentication & Authorization (`tests/auth.spec.ts`)
- Login (`uiLogin` waits for `POST /users/sign_in` HTTP 200, URL leave `/login`, and `localStorage.auth.accessToken`), open sidebar profile dropdown (`button[title*="(Owner)"]`), click `Logout`, verify redirect to `/login` and protected route redirect.
- Invalid credentials return HTTP `401`.
- Protected routes (`/orders`) redirect unauthenticated browsers to `/login`; API returns `401`.
- Role-based access: `waiter` and `cashier` receive HTTP `403` for restricted endpoints (reports, restaurant settings updates).
  - *Note:* `axios.ts` currently calls `window.history.back()` on HTTP `403`; verify browser behavior explicitly during live QA.

### 2. Restaurant Settings (`tests/restaurant-settings.spec.ts`)
- Restaurant profile persistence across reload.
- GST enabled/disabled toggle for `owner`, `admin`, and `manager` (captures and restores original `gst_applicable` in `finally`).
- Read-only UI and disabled toggle for `cashier` and `waiter`.
- Failed settings save (422/500) reverts the toggle to the last persisted server snapshot.
- Existing orders retain their `gst_applicable` snapshot captured at order creation after restaurant settings change (cancels test orders and restores GST setting in `finally`).

### 3. Products & Menu (`tests/products.spec.ts`)
- Category and product create, update, and delete (cleans up test product in `finally`).
- Required `unit` validation (`422` when blank).
- Server-authoritative item price (client-supplied `price` ignored on `POST /api/v1/order_items`).
- Unavailable product rejected by API (`422` when adding a synthetic `is_available: false` product to an order; test cleans up order and product in `finally`).

### 4. Orders & KOT (`tests/orders.spec.ts`)
- Dine-in order creation on free tables; table status transitions to `occupied`.
- Takeaway (`parcel`) order creation without a dining table.
- Order item addition and unsent quantity updates/removal.
- KOT creation and `KITCHEN` badge rendering.
- Sent-item immutability (`PATCH /api/v1/order_items/:id` returns `422`).
- Sent-item cancellation workflow (explicit discard confirmation required if invalid charge edits exist; valid pending edits flush first).
- Takeaway card `item_count` matches backend aggregated `SUM(quantity)` (including `0` for empty orders) without `order_items` embedded in index JSON.

### 5. Fixed Monetary Billing (`tests/orders.spec.ts`)
- Fixed discount amount and fixed service charge amount submitted as monetary values.
- Percentage helper labels display correctly and render `—` when subtotal is `0.00`.
- Invalid discount rejection: negative, empty, malformed, scientific-notation strings, over ceiling (`99999999.99`), and exceeding eligible subtotal.
- Rapid charge edits serialize cleanly and persist the latest valid snapshot (no stale overwrite).
- Pending charge edits flush before checkout, table switch, parcel switch, KOT, and POS exit; failed flush blocks the action and displays server-held values.

### 6. Payments (`tests/payments.spec.ts`)
- Payment modes currently supported by backend enum: `cash`, `upi`, `card`, `mixed`, `nc`.
- Duplicate payment prevention (`422` on second `pay`).
- Finalized-order immutability (`422` on `update` / `pay` / `cancel`).
- **Explicitly deferred (NOT implemented — do not assert as implemented):**
  - Split-tender amount breakdown for `mixed` mode.
  - Server-side underpayment rejection / `amount_received` persistence.
  - Non-cash overpayment rejection.

### 7. Customers (`tests/customers.spec.ts`)
- Customer creation and linking to active orders.
- Customer lookup by phone.
- Charge flush executes before customer UI state mutates; failure preserves prior customer selection.
- Distinct messages for failed lookup (`Customer not found`) vs failed order link (`Failed to link customer to order`).

### 8. Reports & Dashboard (`tests/reports.spec.ts`)
- Business-date (`order_date`) filtering and rejection of `end_date < start_date`.
- Sales totals, tax, discount (consistent sign), and `total_service_charge`.
- Category `gross_sales` labelled pre-discount, pre-service-charge, and pre-tax.
- Empty legitimate reports render `₹0.00` / `0`; missing/incomplete sections render `—` with warning banner and never fabricate zeros.

### 9. Tenant Isolation (`tests/tenant-isolation.spec.ts`)
- Tenant A cannot read or modify Tenant B orders, products, customers, or reports (`404` on cross-tenant IDs).
- Tenant-specific `RestaurantInfo` (including `gst_applicable`) remains isolated.

## Known Frontend Areas Requiring Real-Browser Verification

These behaviors have **not** been verified in a browser in Phase 2.5.1 and must be checked explicitly during live E2E execution:
1. MUI v9 `slotProps` rendering (`₹` adornment, `min`/`max`/`step` attributes, right-alignment, date-picker label shrink) and responsive `Grid size={{ ... }}` layout.
2. Cash Received default value in the Checkout dialog immediately after a charge edit flush (known observation: closure may read pre-flush `currentOrder.total`).
3. Customer registration dialog behavior while mutations are active (inputs/Cancel/backdrop close locking and shared `customerPhone` state).
4. GST settings toggle save, failure rollback, and reload persistence.
5. Table/parcel order switching with pending, failed, and invalid charge edits.
6. `beforeunload` warning when closing/reloading the tab with pending or in-flight charge saves.
7. Per-item notes UI (currently display-only in POS; no entry field exists in `Order.tsx`).
8. JWT 15-minute expiration behavior (no automatic refresh-token retry in `axios.ts`).
