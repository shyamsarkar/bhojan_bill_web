# frozen_string_literal: true

require 'uri'

# Fail-closed database and startup safety guard for isolated Playwright E2E runs.
# Pure Ruby (no Rails/PG dependency) so it can be unit-tested offline and
# invoked before loading Rails or executing any destructive database operation.
module E2eDbSafetyGuard
  class UnsafeDatabaseError < StandardError; end

  REQUIRED_ENV = 'test'
  REQUIRED_PREFIX = 'bhojan_bill_e2e_'
  REQUIRED_NAME_PATTERN = /\Abhojan_bill_e2e_[a-z0-9_]+\z/
  REQUIRED_PORT = '3001'
  REQUIRED_DB_PORT = 5432
  ISOLATED_HOST = '127.0.0.1'
  ISOLATED_PUMA_BIND = 'tcp://127.0.0.1:3001'
  ISOLATED_FRONTEND_ORIGIN = 'http://127.0.0.1:5174'
  ALLOWED_DB_URL_SCHEMES = %w[postgres postgresql].freeze
  ALLOWED_DB_URL_HOSTS = %w[localhost 127.0.0.1 ::1].freeze
  # ActiveRecord 8 named database URL overrides take precedence over DATABASE_URL
  # (e.g., PRIMARY_DATABASE_URL overrides DATABASE_URL for the primary config).
  NAMED_DATABASE_URL_PATTERN = /\A[A-Z0-9_]+_DATABASE_URL\z/
  # libpq environment variables that MUST be absent (reject even blank/whitespace)
  # in E2E mode because they can redirect hosts, inject service/option overrides,
  # or alter authentication/TLS behavior outside database.yml.
  FORBIDDEN_LIBPQ_ENV_VARS = %w[
    PGHOSTADDR
    PGSERVICE
    PGSERVICEFILE
    PGOPTIONS
    PGUSER
    PGPASSWORD
    PGPASSFILE
    PGSSLMODE
    PGCHANNELBINDING
    PGCONNECT_TIMEOUT
    PGTARGETSESSIONATTRS
    PGLOADBALANCEHOSTS
    PGREQUIREAUTH
    PGREQUIREPEER
    PGGSSENCMODE
    PGGSSLIB
    PGGSSDELEGATION
    PGKRBSRVNAME
    PGSSLNEGOTIATION
    PGSSLCOMPRESSION
    PGSSLCERT
    PGSSLKEY
    PGSSLCERTMODE
    PGSSLROOTCERT
    PGSSLCRL
    PGSSLCRLDIR
    PGSSLSNI
    PGSSLMINPROTOCOLVERSION
    PGSSLMAXPROTOCOLVERSION
    PGMINPROTOCOLVERSION
    PGMAXPROTOCOLVERSION
  ].freeze
  # Harmless libpq variables explicitly allowed in E2E mode (documented policy).
  ALLOWED_LIBPQ_ENV_VARS = %w[PGCLIENTENCODING PGAPPNAME].freeze
  SERVER_EXECUTABLES = %w[puma rackup unicorn thin].freeze
  SERVER_SAFE_VALUE_FLAGS = %w[
    -P --pid --pidfile -t --threads -w --workers -u --using --dir --tag -R --restart-cmd
    --idle-timeout --plugin --redirect-stdout --redirect-stderr --state -S -I --include
  ].freeze
  SERVER_SAFE_BOOL_FLAGS = %w[
    -d --daemon -q --quiet -s --silent -v --log-requests --no-config --preload
    --early-hints --log-to-stdout --restart --prune-bundler --redirect-append
    --no-redirect-append --debug
  ].freeze
  CLI_EXECUTABLES = %w[rake e2e_seed.rb].freeze
  CLI_RAILS_COMMANDS = %w[
    console c runner r routes about notes stats secret generate g destroy d test t
  ].freeze
  CLI_RAILS_PREFIXES = %w[db: assets: time: tmp: log: credentials:].freeze

  module_function

  def e2e_mode_enabled?(env: ENV)
    %w[1 true].include?(env['BHOJAN_BILL_E2E_MODE'].to_s.strip.downcase)
  end

  def e2e_target_configured?(env: ENV)
    return true if env['DB_NAME_PSQL'].to_s.strip.start_with?(REQUIRED_PREFIX)
    return true if !env['E2E_FRONTEND_URL'].to_s.strip.empty?
    return true if !env['E2E_API_URL'].to_s.strip.empty?
    return true if truthy_flag?(env['E2E_SERVER_BOOT'])
    return true if truthy_flag?(env['E2E_CLI_BOOT'])

    false
  end

  def server_boot_marker_enabled?(env: ENV)
    truthy_flag?(env['E2E_SERVER_BOOT'])
  end

  def cli_boot_marker_enabled?(env: ENV)
    truthy_flag?(env['E2E_CLI_BOOT'])
  end

  # Fails closed when a process explicitly targets an E2E database or E2E URLs
  # without also setting BHOJAN_BILL_E2E_MODE=1 (or true).
  def require_explicit_e2e_mode_if_targeted!(env: ENV)
    return unless e2e_target_configured?(env: env)
    return if e2e_mode_enabled?(env: env)

    raise UnsafeDatabaseError,
          'E2E database/URL configuration detected without BHOJAN_BILL_E2E_MODE=1. ' \
          'Set BHOJAN_BILL_E2E_MODE=1 explicitly for isolated E2E processes.'
  end

  def server_process?(
    defined_rails_server: false,
    defined_puma_server: false,
    defined_rack_server: false,
    env: ENV,
    program_name: $PROGRAM_NAME,
    argv: ARGV
  )
    return true if defined_rails_server || defined_puma_server || defined_rack_server
    return true if server_boot_marker_enabled?(env: env)

    exec_name = File.basename(program_name.to_s)
    return true if SERVER_EXECUTABLES.include?(exec_name)

    if exec_name == 'rails'
      first_arg = Array(argv).first.to_s.strip
      return true if %w[s server].include?(first_arg)
    end

    false
  end

  def recognized_cli_process?(program_name: $PROGRAM_NAME, argv: ARGV)
    exec_name = File.basename(program_name.to_s)
    return true if CLI_EXECUTABLES.include?(exec_name)

    if exec_name == 'rails'
      first_arg = Array(argv).first.to_s.strip
      return false if first_arg.empty? || %w[s server].include?(first_arg)
      return true if CLI_RAILS_COMMANDS.include?(first_arg)
      return true if CLI_RAILS_PREFIXES.any? { |prefix| first_arg.start_with?(prefix) }
    end

    false
  end

  # Resolves E2E boot mode fail-closed:
  # - Returns :server for recognized server entry points or E2E_SERVER_BOOT=1.
  # - Returns :cli for recognized CLI entry points or E2E_CLI_BOOT=1.
  # - Rejects conflicting markers (e.g., E2E_CLI_BOOT=1 on a server process).
  # - Rejects ambiguous/custom entry points that omit both E2E_SERVER_BOOT=1 and E2E_CLI_BOOT=1.
  def resolve_boot_mode!(
    defined_rails_server: false,
    defined_puma_server: false,
    defined_rack_server: false,
    env: ENV,
    program_name: $PROGRAM_NAME,
    argv: ARGV
  )
    is_server = server_process?(
      defined_rails_server: defined_rails_server,
      defined_puma_server: defined_puma_server,
      defined_rack_server: defined_rack_server,
      env: env,
      program_name: program_name,
      argv: argv
    )
    cli_marker = cli_boot_marker_enabled?(env: env)

    if cli_marker && is_server
      raise UnsafeDatabaseError,
            'Conflicting E2E boot mode: E2E_CLI_BOOT cannot be used with a server process or E2E_SERVER_BOOT=1.'
    end

    return :server if is_server
    return :cli if cli_marker
    return :cli if recognized_cli_process?(program_name: program_name, argv: argv)

    raise UnsafeDatabaseError,
          'Ambiguous E2E boot entry point. Custom servers bypassing config.ru must set E2E_SERVER_BOOT=1 ' \
          '(along with BHOJAN_BILL_E2E_MODE=1, PORT=3001, and CORS_ORIGINS=http://127.0.0.1:5174). ' \
          'E2E CLI scripts must set E2E_CLI_BOOT=1.'
  end

  def resolve_expected_db_name!(env: ENV, configured_db_name: nil, forbidden_db_names: [])
    rails_env = env['RAILS_ENV'].to_s.strip
    if rails_env.empty?
      raise UnsafeDatabaseError, 'RAILS_ENV must be explicitly set to "test" for E2E operations.'
    end
    unless rails_env == REQUIRED_ENV
      raise UnsafeDatabaseError, "RAILS_ENV must be \"test\" for E2E operations (got #{rails_env.inspect})."
    end

    db_base = env['DB_NAME_PSQL'].to_s.strip
    if db_base.empty?
      raise UnsafeDatabaseError, 'DB_NAME_PSQL must be explicitly set for E2E operations.'
    end
    unless db_base.start_with?(REQUIRED_PREFIX) && db_base.match?(REQUIRED_NAME_PATTERN)
      raise UnsafeDatabaseError,
            "DB_NAME_PSQL must start with \"#{REQUIRED_PREFIX}\" and contain only lowercase letters, digits, or underscores (got #{db_base.inspect})."
    end
    if db_base.end_with?('_prod')
      raise UnsafeDatabaseError, "Refusing production-suffixed DB_NAME_PSQL (#{db_base.inspect})."
    end
    if db_base.end_with?('_test')
      raise UnsafeDatabaseError,
            "DB_NAME_PSQL must not already end with \"_test\" (got #{db_base.inspect}); database.yml appends \"_test\" automatically."
    end

    expected_db = "#{db_base}_test"
    forbidden = build_forbidden_names(db_base: db_base, extra: forbidden_db_names, env: env)
    if forbidden.include?(expected_db)
      raise UnsafeDatabaseError,
            "Resolved E2E database name #{expected_db.inspect} conflicts with a forbidden development/production database name."
    end

    verify_named_database_url_overrides!(env: env)
    verify_libpq_env!(env: env, expected_db: expected_db)

    if env['DATABASE_URL'].to_s.empty?
      verify_db_host_psql!(env: env)
    else
      verify_database_url!(env: env, expected_db: expected_db)
    end

    if configured_db_name && !configured_db_name.to_s.strip.empty?
      actual_cfg = configured_db_name.to_s.strip
      unless actual_cfg == expected_db
        raise UnsafeDatabaseError,
              "Configured database name #{actual_cfg.inspect} does not match expected isolated E2E database #{expected_db.inspect}."
      end
    end

    expected_db
  end

  # Rejects any ActiveRecord named database URL override (e.g., PRIMARY_DATABASE_URL,
  # which ActiveRecord 8 prioritizes above DATABASE_URL).
  # Policy: reject any present non-nil *_DATABASE_URL key, including blank/whitespace,
  # because Ruby treats "" as truthy in ActiveRecord's environment_value_for check.
  # Never exposes the URL value or credentials.
  def verify_named_database_url_overrides!(env: ENV)
    env.keys.sort.each do |key|
      key_str = key.to_s
      next unless key_str.match?(NAMED_DATABASE_URL_PATTERN)
      next if env[key].nil?

      raise UnsafeDatabaseError,
            "#{key_str} is not allowed in E2E mode. Use DB_NAME_PSQL (and optionally DATABASE_URL) only."
    end
  end

  # Enforces conservative E2E-only policy on libpq PG* environment variables:
  # - FORBIDDEN_LIBPQ_ENV_VARS: rejected if present and non-nil (even blank/whitespace).
  # - PGHOST / PGDATABASE / PGPORT: if present and non-nil, must exactly match the
  #   isolated local target (blank/whitespace rejected).
  # - ALLOWED_LIBPQ_ENV_VARS (PGCLIENTENCODING, PGAPPNAME): explicitly permitted.
  # Never exposes variable values, passwords, or connection strings.
  def verify_libpq_env!(env: ENV, expected_db:)
    FORBIDDEN_LIBPQ_ENV_VARS.each do |var|
      next if !env.key?(var) || env[var].nil?

      raise UnsafeDatabaseError,
            "#{var} is not allowed in E2E mode because it can alter or redirect the PostgreSQL connection."
    end

    if env.key?('PGHOST') && !env['PGHOST'].nil?
      pg_host = env['PGHOST'].to_s
      if pg_host.strip.empty? || pg_host != pg_host.strip || !ALLOWED_DB_URL_HOSTS.include?(pg_host.downcase)
        raise UnsafeDatabaseError,
              'PGHOST is not allowed for E2E operations (must be localhost, 127.0.0.1, or ::1).'
      end
    end

    if env.key?('PGDATABASE') && !env['PGDATABASE'].nil?
      pg_db = env['PGDATABASE'].to_s
      if pg_db.strip.empty? || pg_db != expected_db
        raise UnsafeDatabaseError,
              'PGDATABASE does not match the expected isolated E2E database.'
      end
    end

    if env.key?('PGPORT') && !env['PGPORT'].nil?
      pg_port = env['PGPORT'].to_s
      unless pg_port == REQUIRED_DB_PORT.to_s
        raise UnsafeDatabaseError,
              "PGPORT must be #{REQUIRED_DB_PORT} for E2E operations."
      end
    end
  end

  # Validates DB_HOST_PSQL when DATABASE_URL is absent.
  # NOTE: config/database.yml configures `host: <%= ENV.fetch("DB_HOST_PSQL") || 'localhost' %>`.
  # Because ENV.fetch has no default argument, a completely unset DB_HOST_PSQL raises
  # KeyError at Rails boot (fails fast — it does NOT silently fall back to 'localhost').
  # When DB_HOST_PSQL is set (including empty/whitespace), it must be an exact loopback host.
  def verify_db_host_psql!(env: ENV)
    return if !env.key?('DB_HOST_PSQL') || env['DB_HOST_PSQL'].nil?

    raw_host = env['DB_HOST_PSQL'].to_s.strip
    if raw_host.empty?
      raise UnsafeDatabaseError,
            'DB_HOST_PSQL must specify an explicit local host (localhost, 127.0.0.1, or ::1) for E2E operations.'
    end

    unless ALLOWED_DB_URL_HOSTS.include?(raw_host.downcase)
      raise UnsafeDatabaseError,
            'DB_HOST_PSQL host is not allowed for E2E operations (must be localhost, 127.0.0.1, or ::1).'
    end
  end

  # Validates DATABASE_URL safely without ever exposing credentials or raw URLs.
  # - Rejects leading/trailing whitespace, whitespace-only values, and embedded newlines.
  # - Rejects any query string (including bare `?`) to prevent libpq/ActiveRecord overrides.
  # - Rejects any URL fragment (including bare `#`).
  # - Requires exact loopback host (localhost, 127.0.0.1, ::1), postgres/postgresql scheme,
  #   expected E2E database name, and port 5432 when explicitly specified.
  def verify_database_url!(env: ENV, expected_db:)
    raw_url = env['DATABASE_URL'].to_s
    return if raw_url.empty?

    if raw_url.strip.empty? || raw_url != raw_url.strip || raw_url.match?(/[\r\n]/)
      raise UnsafeDatabaseError,
            'DATABASE_URL must not contain leading/trailing whitespace or newline characters for E2E operations.'
    end

    parsed = URI.parse(raw_url)
    unless ALLOWED_DB_URL_SCHEMES.include?(parsed.scheme.to_s.downcase)
      raise UnsafeDatabaseError, 'DATABASE_URL uses an unsupported scheme for E2E operations.'
    end

    unless parsed.query.nil?
      raise UnsafeDatabaseError,
            'DATABASE_URL must not contain query parameters for E2E operations.'
    end

    unless parsed.fragment.nil?
      raise UnsafeDatabaseError,
            'DATABASE_URL must not contain a fragment for E2E operations.'
    end

    raw_host = parsed.host.to_s.strip
    if raw_host.empty?
      raise UnsafeDatabaseError,
            'DATABASE_URL must specify an explicit local host (localhost, 127.0.0.1, or ::1) for E2E operations.'
    end
    normalized_host = raw_host.downcase.sub(/\A\[(.*)\]\z/, '\1')
    unless ALLOWED_DB_URL_HOSTS.include?(normalized_host)
      raise UnsafeDatabaseError,
            'DATABASE_URL host is not allowed for E2E operations (must be localhost, 127.0.0.1, or ::1).'
    end

    unless parsed.port.nil?
      unless parsed.port.is_a?(Integer) && parsed.port.between?(1, 65_535) && parsed.port == REQUIRED_DB_PORT
        raise UnsafeDatabaseError,
              "DATABASE_URL port must be #{REQUIRED_DB_PORT} (or omitted) for E2E operations."
      end
    end

    url_db = parsed.path.to_s.sub(%r{\A/}, '').strip
    if url_db.empty?
      raise UnsafeDatabaseError, 'DATABASE_URL is missing a database name and cannot be verified for E2E.'
    end
    unless url_db == expected_db
      raise UnsafeDatabaseError,
            "DATABASE_URL database #{url_db.inspect} does not match expected isolated E2E database #{expected_db.inspect}."
    end
  rescue URI::InvalidURIError
    raise UnsafeDatabaseError, 'DATABASE_URL is malformed and cannot be safely verified for E2E.'
  end

  # Resolves allowed CORS origins for E2E mode.
  # - Server boot (required: true): MUST explicitly supply exact http://127.0.0.1:5174.
  # - CLI boot (required: false): allows omitted CORS_ORIGINS and returns [] (never wildcard).
  #   If CORS_ORIGINS or E2E_FRONTEND_URL is supplied during CLI boot, validates strictly.
  def resolve_cors_origins!(env: ENV, required: true)
    frontend_override = env['E2E_FRONTEND_URL'].to_s.strip
    if !frontend_override.empty? && frontend_override.sub(%r{/+\z}, '') != ISOLATED_FRONTEND_ORIGIN
      raise UnsafeDatabaseError,
            "E2E_FRONTEND_URL must be exactly #{ISOLATED_FRONTEND_ORIGIN.inspect} (got #{frontend_override.inspect})."
    end

    cors_raw = env['CORS_ORIGINS'].to_s
    cors = cors_raw.split(',').map(&:strip).reject(&:empty?)
    if cors.empty?
      if required
        raise UnsafeDatabaseError,
              "CORS_ORIGINS must be explicitly set to #{ISOLATED_FRONTEND_ORIGIN.inspect} for E2E Rails API startup."
      end

      return []
    end

    unless cors == [ISOLATED_FRONTEND_ORIGIN]
      raise UnsafeDatabaseError,
            "CORS_ORIGINS must contain only the exact isolated E2E origin #{ISOLATED_FRONTEND_ORIGIN.inspect} (got #{cors.join(', ').inspect})."
    end

    [ISOLATED_FRONTEND_ORIGIN]
  end

  def verify_cors_and_origin!(env: ENV)
    resolve_cors_origins!(env: env, required: true)
    ISOLATED_FRONTEND_ORIGIN
  end

  # Validates server CLI arguments in E2E server mode so command-line flags cannot
  # override PORT=3001 or bind outside 127.0.0.1 (covers Rails 8, Puma 8, and Rackup 2.3.1).
  # Rejects unrecognized/ambiguous option flags fail-closed.
  def verify_server_argv!(program_name: $PROGRAM_NAME, argv: ARGV)
    exec_name = File.basename(program_name.to_s)
    args = Array(argv).map(&:to_s)
    args = args.drop(1) if exec_name == 'rails' && %w[s server].include?(args.first.to_s.strip)

    i = 0
    while i < args.length
      token = args[i]
      if token == '--'
        raise UnsafeDatabaseError, 'Server argument separator "--" is not allowed in E2E server mode.'
      end

      if !token.start_with?('-') || token == '-'
        i += 1
        next
      end

      # Split --flag=value and short attached forms (-p3000, -b0.0.0.0, -o0.0.0.0, -etest)
      if token.start_with?('--')
        flag, inline_val = token.split('=', 2)
      elsif token.length > 2 && %w[-p -b -o -e -E -c -C -O].include?(token[0, 2])
        flag = token[0, 2]
        inline_val = token[2..]
      else
        flag = token
        inline_val = nil
      end

      case flag
      when '-p', '--port'
        value, i = extract_flag_value!(args, i, flag, inline_val)
        unless value == REQUIRED_PORT
          raise UnsafeDatabaseError,
                "E2E server argument #{flag} must be #{REQUIRED_PORT} (got #{value.inspect})."
        end
      when '-b', '--binding', '--bind'
        value, i = extract_flag_value!(args, i, flag, inline_val)
        validate_bind_argument!(exec_name: exec_name, flag: flag, value: value)
      when '-o', '--host'
        value, i = extract_flag_value!(args, i, flag, inline_val)
        unless value == ISOLATED_HOST
          raise UnsafeDatabaseError,
                "E2E server argument #{flag} must be #{ISOLATED_HOST} (got #{value.inspect})."
        end
      when '-e', '-E', '--environment'
        value, i = extract_flag_value!(args, i, flag, inline_val)
        unless value == REQUIRED_ENV
          raise UnsafeDatabaseError,
                "E2E server argument #{flag} must be #{REQUIRED_ENV} (got #{value.inspect})."
        end
      when '-c', '--config'
        value, i = extract_flag_value!(args, i, flag, inline_val)
        if exec_name == 'puma' || !%w[config.ru ./config.ru].include?(value)
          raise UnsafeDatabaseError,
                "E2E server argument #{flag} cannot override server configuration (#{value.inspect})."
        end
      when '-C'
        # On Rails, -C is --dev-caching (boolean). On Puma, -C is --config PATH (forbidden).
        if exec_name == 'rails'
          i += 1
        else
          raise UnsafeDatabaseError,
                'E2E server argument -C (config file override) is not allowed outside rails server.'
        end
      when '--bind-to-activated-sockets', '-O', '--option'
        raise UnsafeDatabaseError,
              "E2E server argument #{flag} is not allowed because it can override port/binding restrictions."
      else
        if SERVER_SAFE_BOOL_FLAGS.include?(flag) && inline_val.nil?
          i += 1
        elsif SERVER_SAFE_VALUE_FLAGS.include?(flag)
          _val, i = extract_flag_value!(args, i, flag, inline_val)
        elsif flag == '--dev-caching' || flag == '--no-dev-caching'
          i += 1
        else
          raise UnsafeDatabaseError,
                "Unrecognized or ambiguous E2E server argument #{flag.inspect}; refusing to start."
        end
      end
    end
  end

  def verify_server_startup!(env: ENV, configured_db_name: nil, forbidden_db_names: [], program_name: $PROGRAM_NAME, argv: ARGV)
    expected_db = resolve_expected_db_name!(
      env: env,
      configured_db_name: configured_db_name,
      forbidden_db_names: forbidden_db_names
    )

    port = env['PORT'].to_s.strip
    if port.empty?
      raise UnsafeDatabaseError,
            "PORT must be explicitly set to \"#{REQUIRED_PORT}\" for E2E Rails API startup."
    end
    unless port == REQUIRED_PORT
      raise UnsafeDatabaseError,
            "E2E Rails API must use PORT=#{REQUIRED_PORT} (got #{port.inspect})."
    end

    verify_server_argv!(program_name: program_name, argv: argv)
    verify_cors_and_origin!(env: env)
    expected_db
  end

  def verify_connected_database!(connection:, env: ENV, configured_db_name: nil, forbidden_db_names: [])
    expected_db = resolve_expected_db_name!(
      env: env,
      configured_db_name: configured_db_name,
      forbidden_db_names: forbidden_db_names
    )

    if connection.nil?
      raise UnsafeDatabaseError, 'Database connection is required to verify the connected database name.'
    end

    actual_db = extract_connected_db_name(connection)
    if actual_db.empty?
      raise UnsafeDatabaseError, 'Unable to determine connected PostgreSQL database name.'
    end
    unless actual_db == expected_db
      raise UnsafeDatabaseError,
            "Connected database #{actual_db.inspect} does not match expected isolated E2E database #{expected_db.inspect}. Refusing to continue."
    end

    expected_db
  end

  def with_verified_destructive_operation!(connection:, operation:, env: ENV, configured_db_name: nil, forbidden_db_names: [])
    raise UnsafeDatabaseError, 'Destructive operation requires a block.' unless block_given?

    verified_db = verify_connected_database!(
      connection: connection,
      env: env,
      configured_db_name: configured_db_name,
      forbidden_db_names: forbidden_db_names
    )
    yield(verified_db, operation)
  end

  # Unified boot enforcement helper usable by initializers and config.ru.
  def enforce_boot_guard!(env: ENV, configured_db_name: nil, is_server: false, forbidden_db_names: [], connection_provider: nil, program_name: $PROGRAM_NAME, argv: ARGV)
    require_explicit_e2e_mode_if_targeted!(env: env)
    return nil unless e2e_mode_enabled?(env: env)

    expected_db = if is_server
                    verify_server_startup!(
                      env: env,
                      configured_db_name: configured_db_name,
                      forbidden_db_names: forbidden_db_names,
                      program_name: program_name,
                      argv: argv
                    )
                  else
                    resolve_expected_db_name!(
                      env: env,
                      configured_db_name: configured_db_name,
                      forbidden_db_names: forbidden_db_names
                    )
                  end

    if is_server && connection_provider
      verify_connected_database!(
        connection: connection_provider.call,
        env: env,
        configured_db_name: configured_db_name,
        forbidden_db_names: forbidden_db_names
      )
    end

    expected_db
  end

  def extract_flag_value!(args, idx, flag, inline_val)
    if inline_val.nil?
      next_idx = idx + 1
      if next_idx >= args.length || args[next_idx].empty?
        raise UnsafeDatabaseError, "E2E server argument #{flag} requires a value."
      end

      [args[next_idx], idx + 2]
    else
      if inline_val.empty?
        raise UnsafeDatabaseError, "E2E server argument #{flag} requires a non-empty value."
      end

      [inline_val, idx + 1]
    end
  end
  private_class_method :extract_flag_value!

  def validate_bind_argument!(exec_name:, flag:, value:)
    allowed = if flag == '--binding'
                [ISOLATED_HOST]
              elsif flag == '--bind' || exec_name == 'puma'
                [ISOLATED_PUMA_BIND]
              elsif exec_name == 'rails'
                [ISOLATED_HOST]
              else
                [ISOLATED_HOST, ISOLATED_PUMA_BIND]
              end

    unless allowed.include?(value)
      raise UnsafeDatabaseError,
            "E2E server argument #{flag} must be #{allowed.join(' or ')} (got #{value.inspect})."
    end
  end
  private_class_method :validate_bind_argument!

  def truthy_flag?(value)
    %w[1 true].include?(value.to_s.strip.downcase)
  end
  private_class_method :truthy_flag?

  def extract_connected_db_name(connection)
    if connection.respond_to?(:current_database)
      connection.current_database.to_s.strip
    elsif connection.respond_to?(:select_value)
      connection.select_value('SELECT current_database()').to_s.strip
    else
      ''
    end
  end
  private_class_method :extract_connected_db_name

  def build_forbidden_names(db_base:, extra:, env:)
    # NOTE: Does NOT automatically read .env development database names.
    # Callers may pass explicit forbidden names via `forbidden_db_names:` or
    # `ENV['E2E_FORBIDDEN_DB_NAMES']` (comma-separated) in addition to the
    # mandatory `bhojan_bill_e2e_` prefix enforcement.
    names = [db_base, "#{db_base}_prod"]
    names.concat(Array(extra).map { |name| name.to_s.strip }.reject(&:empty?))
    if env['E2E_FORBIDDEN_DB_NAMES']
      names.concat(env['E2E_FORBIDDEN_DB_NAMES'].to_s.split(',').map(&:strip).reject(&:empty?))
    end
    names.uniq
  end
  private_class_method :build_forbidden_names
end
