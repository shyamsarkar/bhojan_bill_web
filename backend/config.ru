# This file is used by Rack-based servers to start the application.

require_relative "config/environment"
require_relative "lib/e2e_db_safety_guard"

# Guarantee E2E server startup checks and actual connected database verification
# run for EVERY Rack/Puma/rackup entry point, not only `rails server`.
if E2eDbSafetyGuard.e2e_mode_enabled?(env: ENV) && E2eDbSafetyGuard.cli_boot_marker_enabled?(env: ENV)
  raise E2eDbSafetyGuard::UnsafeDatabaseError,
        'Conflicting E2E boot mode: E2E_CLI_BOOT cannot be used when starting config.ru.'
end

E2eDbSafetyGuard.enforce_boot_guard!(
  env: ENV,
  configured_db_name: ActiveRecord::Base.configurations.configs_for(env_name: Rails.env).first&.database,
  is_server: true,
  connection_provider: -> { ActiveRecord::Base.connection }
)

run Rails.application
Rails.application.load_server
