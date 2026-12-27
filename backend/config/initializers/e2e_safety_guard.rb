# frozen_string_literal: true

require_relative '../../lib/e2e_db_safety_guard'

# E2E safety guard for Rails initializers.
# - Normal dev/prod/Minitest runs (no BHOJAN_BILL_E2E_MODE and no E2E DB/URL) pass through untouched.
# - Any process setting DB_NAME_PSQL=bhojan_bill_e2e_* or E2E_* URLs MUST set BHOJAN_BILL_E2E_MODE=1.
# - When E2E mode is active, verifies DB naming, DATABASE_URL / DB_HOST_PSQL, and explicit
#   boot mode (server vs CLI). Ambiguous/custom entry points fail closed unless E2E_SERVER_BOOT=1
#   or E2E_CLI_BOOT=1 is explicitly supplied.
# - For any server boot (Rails::Server, Puma::Server, Rack::Server, or E2E_SERVER_BOOT=1),
#   verifies PORT, CORS_ORIGINS, and the actual connected PostgreSQL database before requests
#   are served. Direct Rack/Puma startup is additionally guarded in backend/config.ru.
E2eDbSafetyGuard.require_explicit_e2e_mode_if_targeted!(env: ENV)

if E2eDbSafetyGuard.e2e_mode_enabled?(env: ENV)
  configured_db = ActiveRecord::Base.configurations.configs_for(env_name: Rails.env).first&.database
  boot_mode = E2eDbSafetyGuard.resolve_boot_mode!(
    defined_rails_server: defined?(Rails::Server),
    defined_puma_server: defined?(Puma::Server) || defined?(Puma::Launcher),
    defined_rack_server: defined?(Rack::Server) || defined?(Rackup::Server),
    env: ENV
  )
  is_server = (boot_mode == :server)

  E2eDbSafetyGuard.enforce_boot_guard!(
    env: ENV,
    configured_db_name: configured_db,
    is_server: is_server
  )

  if is_server
    Rails.application.config.after_initialize do
      E2eDbSafetyGuard.verify_connected_database!(
        connection: ActiveRecord::Base.connection,
        env: ENV,
        configured_db_name: ActiveRecord::Base.connection_db_config.database
      )
    end
  end
end
