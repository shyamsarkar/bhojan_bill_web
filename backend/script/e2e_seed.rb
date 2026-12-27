# frozen_string_literal: true

# Synthetic, idempotent, non-destructive bootstrap exclusively for isolated
# Playwright E2E databases. NEVER calls db/seeds.rb, NEVER deletes/truncates
# records, and NEVER reads real credentials.
#
# Usage (ONLY after provisioning the isolated database in a future approved phase):
#   RAILS_ENV=test BHOJAN_BILL_E2E_MODE=1 DB_NAME_PSQL=bhojan_bill_e2e_run_001 \
#     bundle exec ruby script/e2e_seed.rb
#
# CORS_ORIGINS is optional for CLI commands (defaults to an empty allowed-origin
# list, never wildcard). If supplied, it must be exactly http://127.0.0.1:5174.

require_relative '../lib/e2e_db_safety_guard'

# Fail-closed check BEFORE loading Rails or connecting to PostgreSQL.
# Validates RAILS_ENV, DB_NAME_PSQL (prefix, no _test/_prod), DATABASE_URL / DB_HOST_PSQL,
# and explicit CLI boot mode (rejects conflicting E2E_SERVER_BOOT=1).
E2eDbSafetyGuard.require_explicit_e2e_mode_if_targeted!(env: ENV)
expected_db = E2eDbSafetyGuard.resolve_expected_db_name!(env: ENV)
ENV['E2E_CLI_BOOT'] = '1' if ENV['E2E_CLI_BOOT'].to_s.strip.empty?
E2eDbSafetyGuard.resolve_boot_mode!(env: ENV)

require_relative '../config/environment'

# Re-verify actual connected PostgreSQL database name before creating any record.
E2eDbSafetyGuard.verify_connected_database!(
  connection: ActiveRecord::Base.connection,
  env: ENV,
  configured_db_name: ActiveRecord::Base.connection_db_config.database
)

SYNTHETIC_PASSWORD = 'E2eTestPass!2026'

# Deterministic synthetic account provisioning (strictly for the verified isolated E2E DB).
# Always restores documented synthetic profile attributes and password so repeated runs
# remain predictable even if an earlier test changed them. Never logs passwords/digests.
def ensure_user!(email:, first_name:, last_name:)
  user = User.find_or_initialize_by(email: email)
  user.password = SYNTHETIC_PASSWORD
  user.password_confirmation = SYNTHETIC_PASSWORD
  user.first_name = first_name
  user.last_name = last_name
  user.is_active = true
  user.must_change_password = false
  user.save!
  user
end

def ensure_membership!(tenant:, user:, role:)
  membership = Membership.find_or_initialize_by(tenant: tenant, user: user)
  membership.role = role
  membership.save!
  membership
end

def ensure_tenant_fixture!(name:, gst_applicable:, gstin:, address:, phone:, email:, customer_name:, customer_phone:, users:)
  ActiveRecord::Base.transaction do
    tenant = Tenant.find_or_create_by!(name: name) do |t|
      t.status = :active
    end

    ActsAsTenant.with_tenant(tenant) do
      info = RestaurantInfo.find_or_initialize_by(tenant: tenant)
      info.name = name
      info.gst_applicable = gst_applicable
      info.gstin = gstin
      info.address = address
      info.phone = phone
      info.email = email
      info.receipt_footer = 'Synthetic E2E fixture receipt — not a real tax invoice.'
      info.save!

      users.each do |spec|
        user = ensure_user!(
          email: spec[:email],
          first_name: spec[:first_name],
          last_name: spec[:last_name]
        )
        ensure_membership!(tenant: tenant, user: user, role: spec[:role])
      end

      TenantSetupService.setup!(tenant)

      customer = Customer.find_or_initialize_by(phone: customer_phone)
      customer.name = customer_name
      customer.email = "customer.#{customer_phone}@e2e.local"
      customer.loyalty_points ||= 0
      customer.save!
    end

    tenant
  end
end

# Tenant A: GST enabled initially, all 5 supported roles (owner/admin/manager/cashier/waiter).
ensure_tenant_fixture!(
  name: 'E2E Bistro Alpha',
  gst_applicable: true,
  gstin: '27AAAAA0000A1Z5',
  address: '100 Synthetic Test Road, E2E District',
  phone: '9000000100',
  email: 'bistro.alpha@e2e.local',
  customer_name: 'E2E Customer Alpha',
  customer_phone: '9000001001',
  users: [
    { email: 'owner.a@e2e.local',   first_name: 'Alpha', last_name: 'Owner',   role: :owner },
    { email: 'admin.a@e2e.local',   first_name: 'Alpha', last_name: 'Admin',   role: :admin },
    { email: 'manager.a@e2e.local', first_name: 'Alpha', last_name: 'Manager', role: :manager },
    { email: 'cashier.a@e2e.local', first_name: 'Alpha', last_name: 'Cashier', role: :cashier },
    { email: 'waiter.a@e2e.local',  first_name: 'Alpha', last_name: 'Waiter',  role: :waiter }
  ]
)

# Tenant B: GST disabled, used for GST-off and cross-tenant isolation tests.
ensure_tenant_fixture!(
  name: 'E2E Kitchen Beta',
  gst_applicable: false,
  gstin: '29BBBBB0000B1Z6',
  address: '200 Synthetic Isolation Lane, E2E District',
  phone: '9000000200',
  email: 'kitchen.beta@e2e.local',
  customer_name: 'E2E Customer Beta',
  customer_phone: '9000002001',
  users: [
    { email: 'owner.b@e2e.local',   first_name: 'Beta', last_name: 'Owner',   role: :owner },
    { email: 'cashier.b@e2e.local', first_name: 'Beta', last_name: 'Cashier', role: :cashier }
  ]
)

puts "E2E synthetic bootstrap complete for database: #{expected_db}"
puts 'Tenants: "E2E Bistro Alpha" (GST enabled), "E2E Kitchen Beta" (GST disabled)'
puts 'Synthetic local E2E accounts ensured (roles: owner/admin/manager/cashier/waiter for Alpha; owner/cashier for Beta).'
puts 'See e2e/README.md for documented local-only synthetic test credentials.'
