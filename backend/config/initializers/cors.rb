# frozen_string_literal: true

require_relative '../../lib/e2e_db_safety_guard'

# Fail closed with a clear E2E safety error before Rack::Cors configures origins:
# - E2E server startup MUST supply exact http://127.0.0.1:5174.
# - E2E CLI commands (seed, schema:load, runner) may omit CORS_ORIGINS and receive
#   an empty allowed-origin list (never wildcard); if supplied, origins are strictly validated.
# - Normal development and production behavior remains unchanged.
E2eDbSafetyGuard.require_explicit_e2e_mode_if_targeted!(env: ENV)

cors_origins = if E2eDbSafetyGuard.e2e_mode_enabled?(env: ENV)
                 boot_mode = E2eDbSafetyGuard.resolve_boot_mode!(
                   defined_rails_server: defined?(Rails::Server),
                   defined_puma_server: defined?(Puma::Server) || defined?(Puma::Launcher),
                   defined_rack_server: defined?(Rack::Server) || defined?(Rackup::Server),
                   env: ENV
                 )
                 E2eDbSafetyGuard.resolve_cors_origins!(env: ENV, required: boot_mode == :server)
               else
                 ENV['CORS_ORIGINS'].split(',')
               end

Rails.application.config.middleware.insert_before 0, Rack::Cors do
  allow do
    origins(*cors_origins)

    resource '*',
             headers: :any,
             methods: %i[get post patch put delete options],
             credentials: true
  end
end
