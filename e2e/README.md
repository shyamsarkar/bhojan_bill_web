# Bhojan Bill Web — Isolated Playwright E2E Harness

> **Important:** Phase 2.5.1.2 completes offline safety hardening only. **All operational commands below are marked NOT EXECUTED.** Do not run them until explicitly approved for a later E2E execution phase.

## Architecture & Isolation

- **Independent workspace:** `e2e/` keeps `@playwright/test` (`1.66.1`) completely separate from `frontend/package.json` and `frontend/bun.lock`.
- **Dedicated local origins (no auto-start / no `webServer`):**
  - Rails API: `http://127.0.0.1:3001` (`PORT=3001` mandatory in E2E server mode)
  - Vite frontend: `http://127.0.0.1:5174` (exact origin required; overrides to dev ports `5173`/`4173` or `localhost` are rejected)
- **Dedicated disposable database:**
  - `RAILS_ENV=test`
  - `BHOJAN_BILL_E2E_MODE=1` (**mandatory** whenever targeting `bhojan_bill_e2e_*` or E2E URLs)
  - `DB_NAME_PSQL=bhojan_bill_e2e_<run_id>` (must **not** already end in `_test` or `_prod`; resolves to `bhojan_bill_e2e_<run_id>_test`)
- **Fail-closed safety guard:** [e2e_db_safety_guard.rb](../backend/lib/e2e_db_safety_guard.rb) enforces:
  - Explicit `BHOJAN_BILL_E2E_MODE=1|true` if `DB_NAME_PSQL` starts with `bhojan_bill_e2e_`, or if `E2E_FRONTEND_URL`, `E2E_API_URL`, `E2E_SERVER_BOOT`, or `E2E_CLI_BOOT` is set.
  - Exact `PORT=3001` and exact `CORS_ORIGINS=http://127.0.0.1:5174` in E2E server mode. E2E CLI commands (such as `script/e2e_seed.rb`, `rails db:schema:load`, `rails runner`, `rake`) may omit `CORS_ORIGINS` and receive an empty allowed-origin list (never wildcard); if supplied during CLI boot, it is validated strictly.
  - `DATABASE_URL` validation (if present) without leaking credentials — must use `postgres`/`postgresql`, contain **no whitespace/newlines**, **no query string** (including bare `?`), and **no fragment** (including bare `#`), specify an explicit local loopback host (`localhost`, `127.0.0.1`, or `::1`; remote and empty hosts are rejected), use port `5432` (when explicitly provided), and match `${DB_NAME_PSQL}_test`.
  - **Named URL overrides forbidden:** any present non-nil `*_DATABASE_URL` key (including `PRIMARY_DATABASE_URL`, even if blank/whitespace) is rejected in E2E mode so ActiveRecord cannot silently override `DATABASE_URL`.
  - **`libpq` `PG*` environment policy (E2E mode only):**
    - *Forbidden (rejected if present and non-nil, including blank/whitespace):* `PGHOSTADDR`, `PGSERVICE`, `PGSERVICEFILE`, `PGOPTIONS`, `PGUSER`, `PGPASSWORD`, `PGPASSFILE`, `PGSSLMODE`, `PGCHANNELBINDING`, `PGCONNECT_TIMEOUT`, `PGTARGETSESSIONATTRS`, `PGLOADBALANCEHOSTS`, `PGREQUIREAUTH`, `PGREQUIREPEER`, `PGGSSENCMODE`, `PGGSSLIB`, `PGGSSDELEGATION`, `PGKRBSRVNAME`, `PGSSLNEGOTIATION`, `PGSSLCOMPRESSION`, `PGSSLCERT`, `PGSSLKEY`, `PGSSLCERTMODE`, `PGSSLROOTCERT`, `PGSSLCRL`, `PGSSLCRLDIR`, `PGSSLSNI`, `PGSSLMINPROTOCOLVERSION`, `PGSSLMAXPROTOCOLVERSION`, `PGMINPROTOCOLVERSION`, `PGMAXPROTOCOLVERSION`.
    - *Strictly validated if present and non-nil (blank/whitespace rejected):* `PGHOST` (`localhost`, `127.0.0.1`, or `::1`), `PGDATABASE` (must equal `${DB_NAME_PSQL}_test`), `PGPORT` (`5432`).
    - *Explicitly allowed harmless variables:* `PGCLIENTENCODING`, `PGAPPNAME`.
  - `DB_HOST_PSQL` validation (when `DATABASE_URL` is absent) — if explicitly set (including empty/whitespace), must be exactly `localhost`, `127.0.0.1`, or `::1`. *(Note: `backend/config/database.yml` calls `ENV.fetch("DB_HOST_PSQL")` without a default argument, so a completely unset `DB_HOST_PSQL` raises `KeyError` at Rails boot — it fails fast and does **not** fall back to `'localhost'`.)*
  - **Server `ARGV` enforcement (E2E server mode only):** rejects conflicting port/bind/environment/config flags (e.g. `-p`/`--port` ≠ `3001`, `-b`/`--binding`/`-o`/`--host` ≠ `127.0.0.1`, Puma `-b`/`--bind` ≠ `tcp://127.0.0.1:3001`, `--bind-to-activated-sockets`, `-O`/`--option`, Puma `-C`/`--config`, non-`test` `-e`/`--environment`, `--`, and unrecognized flags). Not applied to E2E CLI commands.
  - Actual connected PostgreSQL database name verification before serving requests or performing destructive/bootstrap writes. *(Connected-host address verification is not performed offline to avoid extra DB queries/connections.)*
  - Optional explicit collision list via `E2E_FORBIDDEN_DB_NAMES` (comma-separated). *Note: the guard does NOT automatically read `.env` development DB names into `E2E_FORBIDDEN_DB_NAMES` — isolation relies primarily on the mandatory `bhojan_bill_e2e_` prefix.*
- **Explicit boot-mode contract (CLI vs server):**
  - Recognized standard server entry points: `rails server`, `rails s`, `puma`, `rackup`, `unicorn`, `thin`, and `backend/config.ru` (unconditionally enforced with `is_server: true`).
  - Custom server entry points bypassing `config.ru`: **MUST** set `E2E_SERVER_BOOT=1` before loading `config/environment.rb` (along with `BHOJAN_BILL_E2E_MODE=1`, `PORT=3001`, and `CORS_ORIGINS=http://127.0.0.1:5174`).
  - Recognized standard CLI entry points: `rails db:*`, `rails runner`/`r`, `rails console`/`c`, `rake`, and `script/e2e_seed.rb` (which also explicitly sets `E2E_CLI_BOOT=1` before loading Rails).
  - Custom CLI scripts loading `config/environment.rb`: **MUST** set `E2E_CLI_BOOT=1` before loading Rails.
  - Conflicting markers (`E2E_CLI_BOOT=1` on a server process, `config.ru`, or with `E2E_SERVER_BOOT=1`) and ambiguous/unrecognized entry points fail closed with `UnsafeDatabaseError`.
  - Normal development and production CLI/server startup require no E2E markers.
- **Startup guard coverage across entry points:**
  - `backend/config/initializers/cors.rb` resolves boot mode before `Rack::Cors` initializes: server boots fail closed with `UnsafeDatabaseError` when `CORS_ORIGINS` is missing/invalid; CLI boots configure an empty allowed-origin list when omitted; ambiguous entry points fail closed.
  - `backend/config/initializers/e2e_safety_guard.rb` enforces boot checks for `Rails::Server`, `Puma::Server`/`Puma::Launcher`, `Rack::Server`/`Rackup::Server`, `puma`/`rackup`/`unicorn`/`thin` executables, `rails s`/`rails server`, and `E2E_SERVER_BOOT=1`, plus `after_initialize` connected-DB verification.
  - `backend/config.ru` rejects `E2E_CLI_BOOT=1` and unconditionally runs `enforce_boot_guard!(is_server: true, connection_provider: ...)` before `run Rails.application`, guaranteeing direct `puma` / `rackup` / Rack entry points cannot bypass verification.
- **Desktop repository (`/home/shyam/Projects/bhojan_bill`):** Strictly untouched and out of scope.

## Prohibited Operations

- **NEVER** run `rails db:seed` (the existing `backend/db/seeds.rb` runs `delete_all` on all 13 tables).
- **NEVER** omit `BHOJAN_BILL_E2E_MODE=1` when launching an isolated E2E server or bootstrap.
- **NEVER** run E2E against the normal development database or production database.
- **NEVER** run unqualified `db:reset`, `db:drop`, `TRUNCATE`, or `DELETE` commands.
- **NEVER** use real customer, restaurant, employee, or business data or credentials.
- **NEVER** start E2E on normal dev ports (`3000` / `5173`).

## Required Software & Versions

- Node.js `>= 22` (current: `v26.7.0`) and Bun `1.3.x`
- Ruby `4.0.1` + Bundler (Rails `8.0.5.1`)
- PostgreSQL (accessible on `DB_HOST_PSQL` / `DB_PORT_PSQL`)
- `@playwright/test` `1.66.1` + Chromium (not installed yet)

## Environment Variables

| Variable | Value (Example) | Purpose |
|---|---|---|
| `RAILS_ENV` | `test` | Mandatory for E2E guard & `database.yml` `_test` suffix |
| `BHOJAN_BILL_E2E_MODE` | `1` | Mandatory explicit flag for E2E mode (do not omit) |
| `DB_NAME_PSQL` | `bhojan_bill_e2e_run_001` | Must start with `bhojan_bill_e2e_`, lowercase/digits/underscores, no `_test`/`_prod` suffix |
| `DB_HOST_PSQL` | `127.0.0.1` | Required by `database.yml` when `DATABASE_URL` is absent; must be `localhost`, `127.0.0.1`, or `::1` |
| `DATABASE_URL` | *(unset recommended)* | If present, must be `postgres`/`postgresql`, contain **no query string**, specify explicit loopback host (`localhost`, `127.0.0.1`, or `::1`), and match `${DB_NAME_PSQL}_test` |
| `E2E_SERVER_BOOT` | `1` *(custom servers only)* | Mandatory for custom E2E server entry points that bypass `config.ru` (enforces `BHOJAN_BILL_E2E_MODE=1`, `PORT=3001`, exact `CORS_ORIGINS`, and connected-DB check) |
| `E2E_CLI_BOOT` | `1` *(custom CLI only)* | Mandatory for custom E2E CLI scripts loading Rails (auto-set by `script/e2e_seed.rb`; rejected on server processes or `config.ru`) |
| `E2E_FORBIDDEN_DB_NAMES` | *(optional comma list)* | Extra DB names explicitly forbidden (guard does not auto-read `.env`) |
| `PORT` | `3001` | Mandatory exact port for E2E server startup |
| `CORS_ORIGINS` | `http://127.0.0.1:5174` | Mandatory exact origin for E2E server startup (optional for CLI commands; empty list used if omitted, strictly validated if supplied) |
| `VITE_API_BASE_URL` | `http://127.0.0.1:3001` | Points frontend requests to isolated Rails API |
| `E2E_FRONTEND_URL` | `http://127.0.0.1:5174` | Optional, must equal exact `http://127.0.0.1:5174` |
| `E2E_API_URL` | `http://127.0.0.1:3001` | Optional, must equal exact `http://127.0.0.1:3001` |

## Synthetic Local-Only Test Credentials & Bootstrap Behavior

Created by `backend/script/e2e_seed.rb` (local-only synthetic password: `E2eTestPass!2026`):

- Each tenant fixture (`E2E Bistro Alpha` and `E2E Kitchen Beta`) is wrapped in its own `ActiveRecord::Base.transaction` so a mid-seed failure rolls back that tenant without leaving partial changes or affecting the other tenant. *(Live PostgreSQL rollback verification is pending a provisioned E2E DB.)*
- Repeated execution is idempotent and restores deterministic synthetic profile attributes and the documented synthetic password (strictly inside the verified isolated E2E DB; never logs passwords/digests).
- **Tenant A — `E2E Bistro Alpha`** (`gst_applicable: true`):
  - `owner.a@e2e.local` (`owner`), `admin.a@e2e.local` (`admin`), `manager.a@e2e.local` (`manager`), `cashier.a@e2e.local` (`cashier`), `waiter.a@e2e.local` (`waiter`)
  - Customer: `E2E Customer Alpha` (`9000001001`)
- **Tenant B — `E2E Kitchen Beta`** (`gst_applicable: false`):
  - `owner.b@e2e.local` (`owner`), `cashier.b@e2e.local` (`cashier`)
  - Customer: `E2E Customer Beta` (`9000002001`)

## Fixture Cleanup Strategy

Specs clean up only the synthetic records they create/mutate via scoped API calls inside `finally` blocks:
- Cancel test orders via `POST /api/v1/orders/:id/cancel` (frees `Table 1`/`Table 2`).
- Restore `gst_applicable` to the captured original value for both Tenant A and Tenant B.
- Delete unreferenced synthetic test products created during product CRUD/unavailable tests.
- No broad DB truncation, `delete_all`, or custom production reset endpoints are added.

---

## Future Execution Steps — **NOT EXECUTED**

### 1. Install E2E Dependencies & Playwright Chromium *(NOT EXECUTED)*
```bash
cd e2e
npm install
npx playwright install chromium
```

### 2. Verify PostgreSQL & Create Isolated Database *(NOT EXECUTED)*
Choose a unique `E2E_DB_BASE` starting with `bhojan_bill_e2e_` (without `_test` suffix). Confirm absence before creating:
```bash
export E2E_DB_BASE="bhojan_bill_e2e_run_$(date +%Y%m%d_%H%M%S)"
export E2E_DB_NAME="${E2E_DB_BASE}_test"
echo "Target isolated DB: ${E2E_DB_NAME}"
# SELECT 1 FROM pg_database WHERE datname = '${E2E_DB_NAME}';
# CREATE DATABASE "${E2E_DB_NAME}";
```

### 3. Load Schema Safely *(NOT EXECUTED)*
`CORS_ORIGINS` is optional for CLI commands (empty origin list used when omitted; validated strictly if supplied).
```bash
cd backend
RAILS_ENV=test BHOJAN_BILL_E2E_MODE=1 DB_NAME_PSQL="${E2E_DB_BASE}" \
  bundle exec rails db:schema:load
```

### 4. Run Synthetic Bootstrap *(NOT EXECUTED)*
```bash
cd backend
RAILS_ENV=test BHOJAN_BILL_E2E_MODE=1 DB_NAME_PSQL="${E2E_DB_BASE}" \
  bundle exec ruby script/e2e_seed.rb
```

### 5. Start Isolated Rails API (`127.0.0.1:3001`) *(NOT EXECUTED)*
```bash
cd backend
RAILS_ENV=test BHOJAN_BILL_E2E_MODE=1 DB_NAME_PSQL="${E2E_DB_BASE}" \
  PORT=3001 CORS_ORIGINS=http://127.0.0.1:5174 \
  bundle exec rails s -b 127.0.0.1 -p 3001
```

### 6. Start Isolated Vite Frontend (`127.0.0.1:5174`) *(NOT EXECUTED)*
```bash
cd frontend
VITE_API_BASE_URL=http://127.0.0.1:3001 \
  bun run dev -- --host 127.0.0.1 --port 5174
```

### 7. Run Tests & Inspect Reports *(NOT EXECUTED)*
```bash
cd e2e
npm test
# Single spec:
npx playwright test tests/orders.spec.ts
# View HTML report:
npm run report
```
Failure screenshots and traces are written to `e2e/test-results/`; the HTML report is written to `e2e/playwright-report/`.

### 8. Cleanup Only the Isolated E2E Database *(NOT EXECUTED)*
Always verify the exact database name before dropping:
```bash
case "${E2E_DB_NAME}" in
  bhojan_bill_e2e_*_test) echo "Verified disposable DB: ${E2E_DB_NAME}" ;;
  *) echo "REFUSING unsafe DB name: ${E2E_DB_NAME}" && exit 1 ;;
esac
# Terminate connections and DROP DATABASE "${E2E_DB_NAME}" ONLY after verification.
```
