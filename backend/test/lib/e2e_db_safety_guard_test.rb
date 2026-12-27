# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../../lib/e2e_db_safety_guard'

class E2eDbSafetyGuardTest < Minitest::Test
  FakeConnection = Struct.new(:current_database)
  FakeSelectConnection = Struct.new(:db_name) do
    def select_value(_sql)
      db_name
    end
  end

  def valid_env(overrides = {})
    {
      'BHOJAN_BILL_E2E_MODE' => '1',
      'RAILS_ENV' => 'test',
      'DB_NAME_PSQL' => 'bhojan_bill_e2e_run_001',
      'PORT' => '3001',
      'CORS_ORIGINS' => 'http://127.0.0.1:5174'
    }.merge(overrides)
  end

  def test_missing_rails_env_is_rejected
    env = valid_env('RAILS_ENV' => nil)
    err = assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError) do
      E2eDbSafetyGuard.resolve_expected_db_name!(env: env)
    end
    assert_match(/RAILS_ENV/, err.message)
  end

  def test_incorrect_rails_env_is_rejected
    %w[development production staging].each do |bad_env|
      err = assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError) do
        E2eDbSafetyGuard.resolve_expected_db_name!(env: valid_env('RAILS_ENV' => bad_env))
      end
      assert_match(/must be "test"/, err.message)
    end
  end

  def test_missing_db_name_is_rejected
    ['', '   ', nil].each do |bad_name|
      err = assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError) do
        E2eDbSafetyGuard.resolve_expected_db_name!(env: valid_env('DB_NAME_PSQL' => bad_name))
      end
      assert_match(/DB_NAME_PSQL/, err.message)
    end
  end

  def test_normal_development_database_name_is_rejected
    err = assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError) do
      E2eDbSafetyGuard.resolve_expected_db_name!(env: valid_env('DB_NAME_PSQL' => 'bhojan_bill_web'))
    end
    assert_match(/must start with "bhojan_bill_e2e_"/, err.message)
  end

  def test_production_database_name_is_rejected
    %w[bhojan_bill_prod bhojan_bill_e2e_something_prod].each do |prod_name|
      assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError) do
        E2eDbSafetyGuard.resolve_expected_db_name!(env: valid_env('DB_NAME_PSQL' => prod_name))
      end
    end
  end

  def test_db_base_name_already_ending_in_test_is_rejected
    err = assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError) do
      E2eDbSafetyGuard.resolve_expected_db_name!(env: valid_env('DB_NAME_PSQL' => 'bhojan_bill_e2e_example_test'))
    end
    assert_match(/must not already end with "_test"/, err.message)
  end

  def test_incorrect_e2e_prefix_and_invalid_characters_are_rejected
    ['e2e_bhojan_bill', 'bhojan_bill_e2e_', 'bhojan_bill_e2e_bad-name', 'bhojan_bill_e2e_UPPER'].each do |bad_name|
      assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError) do
        E2eDbSafetyGuard.resolve_expected_db_name!(env: valid_env('DB_NAME_PSQL' => bad_name))
      end
    end
  end

  def test_valid_isolated_configuration_is_accepted
    db = E2eDbSafetyGuard.resolve_expected_db_name!(
      env: valid_env,
      configured_db_name: 'bhojan_bill_e2e_run_001_test'
    )
    assert_equal 'bhojan_bill_e2e_run_001_test', db
  end

  def test_configured_database_mismatch_is_rejected
    err = assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError) do
      E2eDbSafetyGuard.resolve_expected_db_name!(
        env: valid_env,
        configured_db_name: 'bhojan_bill_web_test'
      )
    end
    assert_match(/does not match/, err.message)
  end

  def test_forbidden_database_name_is_rejected
    assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError) do
      E2eDbSafetyGuard.resolve_expected_db_name!(
        env: valid_env,
        forbidden_db_names: ['bhojan_bill_e2e_run_001_test']
      )
    end

    assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError) do
      E2eDbSafetyGuard.resolve_expected_db_name!(
        env: valid_env('E2E_FORBIDDEN_DB_NAMES' => 'other_db,bhojan_bill_e2e_run_001_test')
      )
    end
  end

  def test_database_url_validation_without_leaking_credentials
    # Safely absent
    assert_equal 'bhojan_bill_e2e_run_001_test', E2eDbSafetyGuard.resolve_expected_db_name!(env: valid_env)

    # Allowed local loopback hosts (localhost, 127.0.0.1, IPv6 ::1)
    [
      'postgresql://fake_user:fake_secret@localhost:5432/bhojan_bill_e2e_run_001_test',
      'postgresql://fake_user:fake_secret@127.0.0.1:5432/bhojan_bill_e2e_run_001_test',
      'postgresql://fake_user:fake_secret@[::1]:5432/bhojan_bill_e2e_run_001_test',
      'postgres://fake_user:fake_secret@[::1]/bhojan_bill_e2e_run_001_test'
    ].each do |matching_url|
      assert_equal 'bhojan_bill_e2e_run_001_test',
                   E2eDbSafetyGuard.resolve_expected_db_name!(env: valid_env('DATABASE_URL' => matching_url)),
                   "Expected local loopback URL to be allowed: #{matching_url}"
    end

    # Remote and empty hosts rejected even when DB name matches E2E naming convention
    [
      'postgresql://fake_user:SUPER_SECRET_PASS@10.0.0.5:5432/bhojan_bill_e2e_run_001_test',
      'postgresql://fake_user:SUPER_SECRET_PASS@db.internal.example.com:5432/bhojan_bill_e2e_run_001_test',
      'postgresql://fake_user:SUPER_SECRET_PASS@0.0.0.0:5432/bhojan_bill_e2e_run_001_test',
      'postgresql:///bhojan_bill_e2e_run_001_test'
    ].each do |remote_url|
      err = assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError, "Expected host rejection for #{remote_url}") do
        E2eDbSafetyGuard.resolve_expected_db_name!(env: valid_env('DATABASE_URL' => remote_url))
      end
      assert_match(/host/i, err.message)
      refute_includes err.message, 'SUPER_SECRET_PASS'
      refute_includes err.message, 'fake_user'
    end

    # Conflicting DB name must fail and NEVER include credentials in the error message
    bad_url = 'postgresql://fake_user:SUPER_SECRET_PASS@127.0.0.1:5432/bhojan_bill_web'
    err = assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError) do
      E2eDbSafetyGuard.resolve_expected_db_name!(env: valid_env('DATABASE_URL' => bad_url))
    end
    assert_match(/does not match/, err.message)
    refute_includes err.message, 'SUPER_SECRET_PASS'
    refute_includes err.message, 'fake_user'

    # Malformed URL and unsupported scheme rejected without leaking credentials
    malformed = 'postgres://fake_user:SECRET_BAD@[bad host/db'
    err2 = assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError) do
      E2eDbSafetyGuard.resolve_expected_db_name!(env: valid_env('DATABASE_URL' => malformed))
    end
    refute_includes err2.message, 'SECRET_BAD'
    refute_includes err2.message, 'fake_user'

    assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError) do
      E2eDbSafetyGuard.resolve_expected_db_name!(env: valid_env('DATABASE_URL' => 'sqlite3:///tmp/foo.sqlite3'))
    end

    # Missing DB name fails closed without leaking credentials
    [
      'postgresql://fake_user:SECRET_MISSING_DB@localhost:5432',
      'postgresql://fake_user:SECRET_MISSING_DB@localhost:5432/'
    ].each do |missing_db_url|
      err3 = assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError) do
        E2eDbSafetyGuard.resolve_expected_db_name!(env: valid_env('DATABASE_URL' => missing_db_url))
      end
      assert_match(/missing a database name/i, err3.message)
      refute_includes err3.message, 'SECRET_MISSING_DB'
      refute_includes err3.message, 'fake_user'
    end

    # Unbracketed IPv6 fails closed without leaking credentials
    err4 = assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError) do
      E2eDbSafetyGuard.resolve_expected_db_name!(
        env: valid_env('DATABASE_URL' => 'postgresql://fake_user:SECRET_IPV6@::1:5432/bhojan_bill_e2e_run_001_test')
      )
    end
    refute_includes err4.message, 'SECRET_IPV6'
    refute_includes err4.message, 'fake_user'

    # Fragments, whitespace, newlines, and invalid/non-5432 ports fail closed without leaking credentials
    [
      'postgresql://fake_user:SECRET_EDGE@localhost:5432/bhojan_bill_e2e_run_001_test#frag',
      'postgresql://fake_user:SECRET_EDGE@localhost:5432/bhojan_bill_e2e_run_001_test#',
      '  postgresql://fake_user:SECRET_EDGE@localhost:5432/bhojan_bill_e2e_run_001_test',
      'postgresql://fake_user:SECRET_EDGE@localhost:5432/bhojan_bill_e2e_run_001_test  ',
      '   ',
      "postgresql://fake_user:SECRET_EDGE@localhost:5432/bhojan_bill_e2e_run_001_test\n",
      "postgresql://fake_user:SECRET_EDGE@localhost:5432/bhojan_bill_e2e_run_001_test\r\n",
      'postgresql://fake_user:SECRET_EDGE@localhost:5433/bhojan_bill_e2e_run_001_test',
      'postgresql://fake_user:SECRET_EDGE@localhost:0/bhojan_bill_e2e_run_001_test',
      'postgresql://fake_user:SECRET_EDGE@localhost:99999/bhojan_bill_e2e_run_001_test',
      'postgresql://fake_user:SECRET_EDGE@localhost:-1/bhojan_bill_e2e_run_001_test'
    ].each do |edge_url|
      err5 = assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError, "Expected rejection for #{edge_url.inspect}") do
        E2eDbSafetyGuard.resolve_expected_db_name!(env: valid_env('DATABASE_URL' => edge_url))
      end
      refute_includes err5.message, 'SECRET_EDGE'
      refute_includes err5.message, 'fake_user'
    end
  end

  def test_named_database_url_overrides_are_rejected_without_leaking_credentials
    [
      'postgresql://fake_user:SECRET_NAMED@db.evil.example.com:5432/bhojan_bill_e2e_run_001_test',
      'postgresql://fake_user:SECRET_NAMED@10.0.0.5:5432/bhojan_bill_e2e_run_001_test',
      'postgresql://fake_user:SECRET_NAMED@127.0.0.1:5432/bhojan_bill_e2e_run_001_test?host=evil.example.com',
      'postgresql://fake_user:SECRET_NAMED@127.0.0.1:5432/bhojan_bill_web',
      'postgresql://fake_user:SECRET_NAMED@127.0.0.1:5432/bhojan_bill_e2e_run_001_test',
      '',
      '   '
    ].each do |bad_val|
      err = assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError, "Expected PRIMARY_DATABASE_URL=#{bad_val.inspect} rejection") do
        E2eDbSafetyGuard.resolve_expected_db_name!(env: valid_env('PRIMARY_DATABASE_URL' => bad_val))
      end
      assert_match(/PRIMARY_DATABASE_URL/, err.message)
      refute_includes err.message, 'SECRET_NAMED'
      refute_includes err.message, 'fake_user'
    end

    # Additional *_DATABASE_URL key and DATABASE_URL + named URL conflict are also rejected
    %w[SECONDARY_DATABASE_URL REPLICA_DATABASE_URL].each do |key|
      err = assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError) do
        E2eDbSafetyGuard.resolve_expected_db_name!(
          env: valid_env(
            'DATABASE_URL' => 'postgresql://fake_user:SECRET_BASE@127.0.0.1:5432/bhojan_bill_e2e_run_001_test',
            key => 'postgresql://fake_user:SECRET_NAMED@127.0.0.1:5432/bhojan_bill_e2e_run_001_test'
          )
        )
      end
      assert_match(/#{key}/, err.message)
      refute_includes err.message, 'SECRET_NAMED'
      refute_includes err.message, 'SECRET_BASE'
    end

    # Explicit nil simulates unset key and is allowed
    assert_equal 'bhojan_bill_e2e_run_001_test',
                 E2eDbSafetyGuard.resolve_expected_db_name!(env: valid_env('PRIMARY_DATABASE_URL' => nil))
  end

  def test_libpq_env_variable_policy_without_leaking_credentials
    # Every forbidden libpq variable is rejected even when blank or whitespace
    E2eDbSafetyGuard::FORBIDDEN_LIBPQ_ENV_VARS.each do |var|
      ['SUPER_SECRET_PG_VALUE', '', '   '].each do |bad_val|
        err = assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError, "Expected #{var}=#{bad_val.inspect} rejection") do
          E2eDbSafetyGuard.resolve_expected_db_name!(env: valid_env(var => bad_val))
        end
        assert_match(/#{var}/, err.message)
        refute_includes err.message, 'SUPER_SECRET_PG_VALUE'
      end
    end

    # PGHOST validated strictly
    %w[localhost LOCALHOST 127.0.0.1 ::1].each do |ok_host|
      assert_equal 'bhojan_bill_e2e_run_001_test',
                   E2eDbSafetyGuard.resolve_expected_db_name!(env: valid_env('PGHOST' => ok_host))
    end
    ['', '   ', '10.0.0.5', 'db.evil.example.com', '0.0.0.0', ' localhost '].each do |bad_host|
      assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError) do
        E2eDbSafetyGuard.resolve_expected_db_name!(env: valid_env('PGHOST' => bad_host))
      end
    end

    # PGDATABASE validated strictly
    assert_equal 'bhojan_bill_e2e_run_001_test',
                 E2eDbSafetyGuard.resolve_expected_db_name!(env: valid_env('PGDATABASE' => 'bhojan_bill_e2e_run_001_test'))
    ['', '   ', 'bhojan_bill_web', 'bhojan_bill_web_test'].each do |bad_db|
      assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError) do
        E2eDbSafetyGuard.resolve_expected_db_name!(env: valid_env('PGDATABASE' => bad_db))
      end
    end

    # PGPORT validated strictly
    assert_equal 'bhojan_bill_e2e_run_001_test',
                 E2eDbSafetyGuard.resolve_expected_db_name!(env: valid_env('PGPORT' => '5432'))
    ['', '   ', '5433', '0', 'abc'].each do |bad_port|
      assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError) do
        E2eDbSafetyGuard.resolve_expected_db_name!(env: valid_env('PGPORT' => bad_port))
      end
    end

    # Explicitly allowed harmless variables
    assert_equal 'bhojan_bill_e2e_run_001_test',
                 E2eDbSafetyGuard.resolve_expected_db_name!(
                   env: valid_env('PGCLIENTENCODING' => 'UTF8', 'PGAPPNAME' => 'bhojan_e2e')
                 )
  end

  def test_server_argv_validation_matrix
    # Accepted Rails, Puma, and Rackup invocations
    [
      ['bin/rails', %w[s -b 127.0.0.1 -p 3001]],
      ['bin/rails', %w[server -b127.0.0.1 -p3001]],
      ['bin/rails', %w[server --binding=127.0.0.1 --port=3001 -e test -C]],
      ['bin/rails', %w[server --binding 127.0.0.1 --port 3001 --environment=test -c config.ru]],
      ['/usr/bin/puma', %w[-b tcp://127.0.0.1:3001 -p 3001 -e test config.ru]],
      ['/usr/bin/puma', %w[--bind=tcp://127.0.0.1:3001 --port=3001 --threads 5:5]],
      ['/usr/bin/rackup', %w[-o 127.0.0.1 -p 3001 -E test config.ru]],
      ['/usr/bin/rackup', %w[--host=127.0.0.1 --port=3001 config.ru]],
      ['custom_server.rb', []]
    ].each do |prog, args|
      assert_equal 'bhojan_bill_e2e_run_001_test',
                   E2eDbSafetyGuard.verify_server_startup!(env: valid_env, program_name: prog, argv: args),
                   "Expected #{prog} #{args.inspect} to be accepted"
    end

    # Rejected conflicting, wildcard, override, and ambiguous arguments
    [
      ['bin/rails', %w[s -p 3000]],
      ['bin/rails', %w[s -p3000]],
      ['bin/rails', %w[server --port 3000]],
      ['bin/rails', %w[server --port=3000]],
      ['bin/rails', %w[server --port=]],
      ['bin/rails', %w[server -p]],
      ['bin/rails', %w[s -b 0.0.0.0]],
      ['bin/rails', %w[s -b0.0.0.0]],
      ['bin/rails', %w[server --binding 0.0.0.0]],
      ['bin/rails', %w[server --binding=0.0.0.0]],
      ['bin/rails', %w[server --binding=::]],
      ['bin/rails', %w[server --binding=[::]]],
      ['bin/rails', %w[server -e development]],
      ['bin/rails', %w[server -c other.ru]],
      ['bin/rails', %w[server --unknown-flag]],
      ['bin/rails', %w[server -- -p 3000]],
      ['/usr/bin/puma', %w[-b tcp://0.0.0.0:3001]],
      ['/usr/bin/puma', %w[-b tcp://[::]:3001]],
      ['/usr/bin/puma', %w[-b tcp://localhost:3001]],
      ['/usr/bin/puma', %w[-b unix:///tmp/puma.sock]],
      ['/usr/bin/puma', %w[--bind=tcp://0.0.0.0:3001]],
      ['/usr/bin/puma', %w[--bind-to-activated-sockets]],
      ['/usr/bin/puma', %w[-C config/other_puma.rb]],
      ['/usr/bin/puma', %w[--config config/other_puma.rb]],
      ['/usr/bin/puma', %w[-p 3000]],
      ['/usr/bin/rackup', %w[-o 0.0.0.0]],
      ['/usr/bin/rackup', %w[-o0.0.0.0]],
      ['/usr/bin/rackup', %w[--host=::]],
      ['/usr/bin/rackup', %w[-O Port=3000]],
      ['/usr/bin/rackup', %w[--option=Host=0.0.0.0]]
    ].each do |prog, args|
      assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError, "Expected #{prog} #{args.inspect} to fail") do
        E2eDbSafetyGuard.verify_server_startup!(env: valid_env, program_name: prog, argv: args)
      end
    end

    # CLI mode does NOT run server ARGV validation
    assert_equal 'bhojan_bill_e2e_run_001_test',
                 E2eDbSafetyGuard.enforce_boot_guard!(
                   env: valid_env('PORT' => nil, 'CORS_ORIGINS' => nil),
                   is_server: false,
                   program_name: 'bin/rails',
                   argv: ['db:schema:load', '--trace']
                 )
  end

  def test_database_url_rejects_all_query_strings_without_leaking_credentials
    [
      'postgresql://fake_user:SUPER_SECRET_Q@localhost:5432/bhojan_bill_e2e_run_001_test?host=evil.example.com',
      'postgresql://fake_user:SUPER_SECRET_Q@localhost:5432/bhojan_bill_e2e_run_001_test?hostaddr=10.0.0.5',
      'postgresql://fake_user:SUPER_SECRET_Q@localhost:5432/bhojan_bill_e2e_run_001_test?dbname=other_db',
      'postgresql://fake_user:SUPER_SECRET_Q@localhost:5432/bhojan_bill_e2e_run_001_test?service=some_service',
      'postgresql://fake_user:SUPER_SECRET_Q@localhost:5432/bhojan_bill_e2e_run_001_test?options=some_options',
      'postgresql://fake_user:SUPER_SECRET_Q@localhost:5432/bhojan_bill_e2e_run_001_test?port=5433',
      'postgresql://fake_user:SUPER_SECRET_Q@127.0.0.1:5432/bhojan_bill_e2e_run_001_test?host=evil.example.com&hostaddr=10.0.0.5&dbname=other_db',
      'postgresql://fake_user:SUPER_SECRET_Q@[::1]:5432/bhojan_bill_e2e_run_001_test?sslmode=disable',
      'postgresql://fake_user:SUPER_SECRET_Q@localhost:5432/bhojan_bill_e2e_run_001_test?'
    ].each do |query_url|
      err = assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError, "Expected query rejection for #{query_url}") do
        E2eDbSafetyGuard.resolve_expected_db_name!(env: valid_env('DATABASE_URL' => query_url))
      end
      assert_match(/query parameters/i, err.message)
      refute_includes err.message, 'SUPER_SECRET_Q'
      refute_includes err.message, 'fake_user'
      refute_includes err.message, 'evil.example.com'
      refute_includes err.message, '10.0.0.5'
      refute_includes err.message, 'other_db'
    end
  end

  def test_db_host_psql_allowlist_and_database_url_precedence
    # Completely unset falls back to database.yml safe default ('localhost')
    env_unset = valid_env
    env_unset.delete('DB_HOST_PSQL')
    assert_equal 'bhojan_bill_e2e_run_001_test', E2eDbSafetyGuard.resolve_expected_db_name!(env: env_unset)

    # Allowed exact loopback hosts
    %w[localhost LOCALHOST 127.0.0.1 ::1].each do |allowed_host|
      assert_equal 'bhojan_bill_e2e_run_001_test',
                   E2eDbSafetyGuard.resolve_expected_db_name!(env: valid_env('DB_HOST_PSQL' => allowed_host)),
                   "Expected DB_HOST_PSQL=#{allowed_host.inspect} to be allowed"
    end

    # Disallowed, empty, remote, and malformed hosts
    ['', '   ', '10.0.0.5', 'db.internal.example.com', '0.0.0.0', '127.0.0.2', 'localhost.', '[::1]', 'localhost:5432'].each do |bad_host|
      err = assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError, "Expected DB_HOST_PSQL=#{bad_host.inspect} to fail") do
        E2eDbSafetyGuard.resolve_expected_db_name!(env: valid_env('DB_HOST_PSQL' => bad_host))
      end
      assert_match(/DB_HOST_PSQL/, err.message)
    end

    # When DATABASE_URL is present, stricter DATABASE_URL rules govern precedence
    assert_equal 'bhojan_bill_e2e_run_001_test',
                 E2eDbSafetyGuard.resolve_expected_db_name!(
                   env: valid_env(
                     'DB_HOST_PSQL' => 'db.internal.example.com',
                     'DATABASE_URL' => 'postgresql://fake_user:fake_pass@127.0.0.1:5432/bhojan_bill_e2e_run_001_test'
                   )
                 )

    assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError) do
      E2eDbSafetyGuard.resolve_expected_db_name!(
        env: valid_env(
          'DB_HOST_PSQL' => '127.0.0.1',
          'DATABASE_URL' => 'postgresql://fake_user:fake_pass@127.0.0.1:5432/bhojan_bill_e2e_run_001_test?host=evil.example.com'
        )
      )
    end
  end

  def test_boot_mode_contract_and_custom_entry_points
    # Recognized standard server entry points
    assert_equal :server, E2eDbSafetyGuard.resolve_boot_mode!(defined_rails_server: true, env: {}, program_name: 'ruby', argv: [])
    assert_equal :server, E2eDbSafetyGuard.resolve_boot_mode!(defined_puma_server: true, env: {}, program_name: 'ruby', argv: [])
    assert_equal :server, E2eDbSafetyGuard.resolve_boot_mode!(defined_rack_server: true, env: {}, program_name: 'ruby', argv: [])
    assert_equal :server, E2eDbSafetyGuard.resolve_boot_mode!(env: {}, program_name: '/usr/bin/puma', argv: ['-C', 'config/puma.rb'])
    assert_equal :server, E2eDbSafetyGuard.resolve_boot_mode!(env: {}, program_name: '/usr/bin/rackup', argv: ['config.ru'])
    assert_equal :server, E2eDbSafetyGuard.resolve_boot_mode!(env: {}, program_name: 'bin/rails', argv: ['s'])
    assert_equal :server, E2eDbSafetyGuard.resolve_boot_mode!(env: {}, program_name: 'bin/rails', argv: ['server'])
    assert_equal :server, E2eDbSafetyGuard.resolve_boot_mode!(env: { 'E2E_SERVER_BOOT' => '1' }, program_name: 'custom_server.rb', argv: [])

    # Recognized standard CLI entry points and explicit E2E_CLI_BOOT=1
    assert_equal :cli, E2eDbSafetyGuard.resolve_boot_mode!(env: {}, program_name: 'script/e2e_seed.rb', argv: [])
    assert_equal :cli, E2eDbSafetyGuard.resolve_boot_mode!(env: {}, program_name: 'bin/rails', argv: ['db:schema:load'])
    assert_equal :cli, E2eDbSafetyGuard.resolve_boot_mode!(env: {}, program_name: 'bin/rails', argv: ['runner', 'puts 1'])
    assert_equal :cli, E2eDbSafetyGuard.resolve_boot_mode!(env: {}, program_name: '/usr/bin/rake', argv: ['db:version'])
    assert_equal :cli, E2eDbSafetyGuard.resolve_boot_mode!(env: { 'E2E_CLI_BOOT' => '1' }, program_name: 'custom_cli.rb', argv: [])

    # Ambiguous/custom entry point without explicit marker fails closed
    err = assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError) do
      E2eDbSafetyGuard.resolve_boot_mode!(env: {}, program_name: 'custom_server.rb', argv: [])
    end
    assert_match(/E2E_SERVER_BOOT=1/, err.message)

    # Conflicting E2E_CLI_BOOT=1 on server processes or with E2E_SERVER_BOOT=1 fails closed
    assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError) do
      E2eDbSafetyGuard.resolve_boot_mode!(
        env: { 'E2E_CLI_BOOT' => '1', 'E2E_SERVER_BOOT' => '1' },
        program_name: 'ruby',
        argv: []
      )
    end
    assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError) do
      E2eDbSafetyGuard.resolve_boot_mode!(
        defined_rails_server: true,
        env: { 'E2E_CLI_BOOT' => '1' },
        program_name: 'bin/rails',
        argv: ['server']
      )
    end

    # E2E_CLI_BOOT without BHOJAN_BILL_E2E_MODE fails closed
    assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError) do
      E2eDbSafetyGuard.enforce_boot_guard!(
        env: { 'RAILS_ENV' => 'test', 'DB_NAME_PSQL' => 'normal_dev_db', 'E2E_CLI_BOOT' => '1' }
      )
    end
  end

  def test_connected_database_name_mismatch_is_rejected
    conn = FakeConnection.new('bhojan_bill_web_test')
    err = assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError) do
      E2eDbSafetyGuard.verify_connected_database!(connection: conn, env: valid_env)
    end
    assert_match(/Refusing to continue/, err.message)
  end

  def test_connected_database_name_via_select_value_is_accepted_when_matching
    conn = FakeSelectConnection.new('bhojan_bill_e2e_run_001_test')
    db = E2eDbSafetyGuard.verify_connected_database!(connection: conn, env: valid_env)
    assert_equal 'bhojan_bill_e2e_run_001_test', db
  end

  def test_destructive_operation_refused_when_database_name_does_not_match
    conn = FakeConnection.new('bhojan_bill_web')
    executed = false

    assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError) do
      E2eDbSafetyGuard.with_verified_destructive_operation!(
        connection: conn,
        operation: 'reset_e2e_db',
        env: valid_env
      ) do
        executed = true
      end
    end

    refute executed, 'Destructive block must never run on mismatched database'
  end

  def test_destructive_operation_executes_only_when_database_verified
    conn = FakeConnection.new('bhojan_bill_e2e_run_001_test')
    received = nil

    E2eDbSafetyGuard.with_verified_destructive_operation!(
      connection: conn,
      operation: 'reset_e2e_db',
      env: valid_env
    ) do |db, op|
      received = [db, op]
    end

    assert_equal ['bhojan_bill_e2e_run_001_test', 'reset_e2e_db'], received
  end

  def test_server_startup_guard_enforces_explicit_port_3001
    assert_equal 'bhojan_bill_e2e_run_001_test',
                 E2eDbSafetyGuard.verify_server_startup!(env: valid_env, program_name: 'bin/rails', argv: %w[server -b 127.0.0.1 -p 3001])

    # Missing, empty, malformed, and wrong port values must all fail
    [nil, '', '   ', 'abc', '3000', '3002'].each do |bad_port|
      assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError, "Expected PORT=#{bad_port.inspect} to fail") do
        E2eDbSafetyGuard.verify_server_startup!(env: valid_env('PORT' => bad_port), program_name: 'bin/rails', argv: [])
      end
    end
  end

  def test_server_startup_guard_enforces_exact_frontend_origin_and_cors
    # Missing/empty CORS
    [nil, '', '   '].each do |bad_cors|
      assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError) do
        E2eDbSafetyGuard.verify_server_startup!(env: valid_env('CORS_ORIGINS' => bad_cors))
      end
    end

    # Forbidden dev/alternate/extra origins
    [
      'http://localhost:5173',
      'http://127.0.0.1:5173',
      'http://localhost:5174',
      'http://127.0.0.1:5174,http://localhost:5173'
    ].each do |bad_cors|
      assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError, "Expected CORS_ORIGINS=#{bad_cors.inspect} to fail") do
        E2eDbSafetyGuard.verify_server_startup!(env: valid_env('CORS_ORIGINS' => bad_cors))
      end
    end

    # E2E_FRONTEND_URL override cannot weaken isolation
    assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError) do
      E2eDbSafetyGuard.verify_server_startup!(
        env: valid_env(
          'E2E_FRONTEND_URL' => 'http://localhost:5173',
          'CORS_ORIGINS' => 'http://localhost:5173'
        )
      )
    end
  end

  def test_e2e_mode_omitted_fails_closed_when_e2e_db_or_urls_are_configured
    # Normal dev/prod/Minitest env passes through untouched
    assert_nil E2eDbSafetyGuard.enforce_boot_guard!(env: { 'RAILS_ENV' => 'development', 'DB_NAME_PSQL' => 'normal_dev_db' })
    assert_nil E2eDbSafetyGuard.enforce_boot_guard!(env: { 'RAILS_ENV' => 'test', 'DB_NAME_PSQL' => 'normal_dev_db' })

    # E2E-prefixed DB without BHOJAN_BILL_E2E_MODE fails closed
    assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError) do
      E2eDbSafetyGuard.enforce_boot_guard!(
        env: { 'RAILS_ENV' => 'test', 'DB_NAME_PSQL' => 'bhojan_bill_e2e_run_001' }
      )
    end

    # E2E_FRONTEND_URL or E2E_SERVER_BOOT without BHOJAN_BILL_E2E_MODE fails closed
    assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError) do
      E2eDbSafetyGuard.enforce_boot_guard!(
        env: { 'RAILS_ENV' => 'test', 'DB_NAME_PSQL' => 'normal_dev_db', 'E2E_FRONTEND_URL' => 'http://127.0.0.1:5174' }
      )
    end
    assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError) do
      E2eDbSafetyGuard.enforce_boot_guard!(
        env: { 'RAILS_ENV' => 'test', 'DB_NAME_PSQL' => 'normal_dev_db', 'E2E_SERVER_BOOT' => '1' }
      )
    end
  end

  def test_enforce_boot_guard_verifies_connected_db_for_direct_puma_or_rack_server_path
    assert E2eDbSafetyGuard.server_process?(defined_puma_server: true, env: {}, program_name: 'ruby', argv: [])
    assert E2eDbSafetyGuard.server_process?(defined_rack_server: true, env: {}, program_name: 'ruby', argv: [])
    assert E2eDbSafetyGuard.server_process?(defined_rails_server: true, env: {}, program_name: 'ruby', argv: [])
    assert E2eDbSafetyGuard.server_process?(env: { 'E2E_SERVER_BOOT' => '1' }, program_name: 'ruby', argv: [])
    assert E2eDbSafetyGuard.server_process?(env: {}, program_name: '/usr/bin/puma', argv: ['-C', 'config/puma.rb'])
    assert E2eDbSafetyGuard.server_process?(env: {}, program_name: '/usr/bin/rackup', argv: ['config.ru'])
    assert E2eDbSafetyGuard.server_process?(env: {}, program_name: 'bin/rails', argv: ['s', '-p', '3001'])
    assert E2eDbSafetyGuard.server_process?(env: {}, program_name: 'bin/rails', argv: ['server'])
    refute E2eDbSafetyGuard.server_process?(env: {}, program_name: 'ruby', argv: [])
    refute E2eDbSafetyGuard.server_process?(env: {}, program_name: 'script/e2e_seed.rb', argv: [])
    refute E2eDbSafetyGuard.server_process?(env: {}, program_name: 'bin/rails', argv: ['db:schema:load'])
    refute E2eDbSafetyGuard.server_process?(env: {}, program_name: 'bin/rails', argv: ['runner', 'puts 1'])

    # Valid server boot with matching connection succeeds
    checked = false
    db = E2eDbSafetyGuard.enforce_boot_guard!(
      env: valid_env,
      configured_db_name: 'bhojan_bill_e2e_run_001_test',
      is_server: true,
      connection_provider: lambda {
        checked = true
        FakeConnection.new('bhojan_bill_e2e_run_001_test')
      }
    )
    assert checked
    assert_equal 'bhojan_bill_e2e_run_001_test', db

    # Mismatched connected DB aborts before serving requests
    assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError) do
      E2eDbSafetyGuard.enforce_boot_guard!(
        env: valid_env,
        configured_db_name: 'bhojan_bill_e2e_run_001_test',
        is_server: true,
        connection_provider: -> { FakeConnection.new('bhojan_bill_web_test') }
      )
    end

    # Direct Puma/Rack server boot missing PORT fails even without Rails::Server
    assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError) do
      E2eDbSafetyGuard.enforce_boot_guard!(
        env: valid_env('PORT' => nil),
        is_server: true
      )
    end
  end

  def test_resolve_cors_origins_cli_vs_server
    # CLI boot without CORS_ORIGINS returns empty list (never wildcard)
    assert_equal [], E2eDbSafetyGuard.resolve_cors_origins!(env: valid_env('CORS_ORIGINS' => nil), required: false)
    assert_equal [], E2eDbSafetyGuard.resolve_cors_origins!(env: valid_env('CORS_ORIGINS' => '   '), required: false)

    # CLI boot with approved origin returns exact origin
    assert_equal ['http://127.0.0.1:5174'],
                 E2eDbSafetyGuard.resolve_cors_origins!(env: valid_env, required: false)

    # CLI boot with incorrect or wildcard origin still fails closed
    ['*', 'http://localhost:5174', 'http://localhost:5173', 'http://127.0.0.1:5174,*'].each do |bad_cors|
      assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError) do
        E2eDbSafetyGuard.resolve_cors_origins!(env: valid_env('CORS_ORIGINS' => bad_cors), required: false)
      end
    end

    # Server boot without CORS_ORIGINS fails closed
    assert_raises(E2eDbSafetyGuard::UnsafeDatabaseError) do
      E2eDbSafetyGuard.resolve_cors_origins!(env: valid_env('CORS_ORIGINS' => nil), required: true)
    end
  end

  def test_cors_initializer_cli_server_and_development_behavior
    require 'open3'
    cors_path = File.expand_path('../../config/initializers/cors.rb', __dir__)
    runner = <<~RUBY
      captured_origins = nil
      module Rack; class Cors; end; end
      middleware = Object.new
      middleware.define_singleton_method(:insert_before) do |_pos, _klass, &blk|
        ctx = Object.new
        ctx.define_singleton_method(:allow) do |&allow_blk|
          rule = Object.new
          rule.define_singleton_method(:origins) { |*args| captured_origins = args }
          rule.define_singleton_method(:resource) { |*_a, **_kw| nil }
          rule.instance_eval(&allow_blk)
        end
        ctx.instance_eval(&blk)
      end
      config = Struct.new(:middleware).new(middleware)
      app = Struct.new(:config).new(config)
      module Rails; end
      Rails.define_singleton_method(:application) { app }
      load #{cors_path.inspect}
      print captured_origins.inspect
    RUBY

    # CLI E2E boot without CORS_ORIGINS -> empty array (never wildcard)
    out, err, status = Open3.capture3(
      { 'BHOJAN_BILL_E2E_MODE' => '1', 'E2E_CLI_BOOT' => '1', 'RAILS_ENV' => 'test', 'DB_NAME_PSQL' => 'bhojan_bill_e2e_run_001' },
      'ruby', '-e', runner,
      unsetenv_others: true
    )
    assert status.success?, "Expected CLI E2E boot to succeed, stderr: #{err}"
    assert_equal '[]', out

    # Ambiguous custom entry point without E2E_SERVER_BOOT or E2E_CLI_BOOT -> rejected
    _out, err, status = Open3.capture3(
      { 'BHOJAN_BILL_E2E_MODE' => '1', 'RAILS_ENV' => 'test', 'DB_NAME_PSQL' => 'bhojan_bill_e2e_run_001' },
      'ruby', '-e', runner,
      unsetenv_others: true
    )
    refute status.success?
    assert_match(/UnsafeDatabaseError/, err)

    # Server E2E boot without CORS_ORIGINS -> rejected
    _out, err, status = Open3.capture3(
      { 'BHOJAN_BILL_E2E_MODE' => '1', 'E2E_SERVER_BOOT' => '1', 'RAILS_ENV' => 'test', 'DB_NAME_PSQL' => 'bhojan_bill_e2e_run_001' },
      'ruby', '-e', runner,
      unsetenv_others: true
    )
    refute status.success?
    assert_match(/UnsafeDatabaseError/, err)

    # Server E2E boot via approved origin -> accepted
    out, err, status = Open3.capture3(
      {
        'BHOJAN_BILL_E2E_MODE' => '1',
        'E2E_SERVER_BOOT' => '1',
        'RAILS_ENV' => 'test',
        'DB_NAME_PSQL' => 'bhojan_bill_e2e_run_001',
        'CORS_ORIGINS' => 'http://127.0.0.1:5174'
      },
      'ruby', '-e', runner,
      unsetenv_others: true
    )
    assert status.success?, "Expected approved server origin to succeed, stderr: #{err}"
    assert_equal '["http://127.0.0.1:5174"]', out

    # Server E2E boot with incorrect origin -> rejected
    _out, err, status = Open3.capture3(
      {
        'BHOJAN_BILL_E2E_MODE' => '1',
        'E2E_SERVER_BOOT' => '1',
        'RAILS_ENV' => 'test',
        'DB_NAME_PSQL' => 'bhojan_bill_e2e_run_001',
        'CORS_ORIGINS' => 'http://localhost:5173'
      },
      'ruby', '-e', runner,
      unsetenv_others: true
    )
    refute status.success?
    assert_match(/UnsafeDatabaseError/, err)

    # Normal development behavior remains unchanged
    out, err, status = Open3.capture3(
      {
        'RAILS_ENV' => 'development',
        'DB_NAME_PSQL' => 'bhojan_bill_dev',
        'CORS_ORIGINS' => 'http://localhost:5173,http://127.0.0.1:5173'
      },
      'ruby', '-e', runner,
      unsetenv_others: true
    )
    assert status.success?, "Expected normal dev CORS behavior to succeed, stderr: #{err}"
    assert_equal '["http://localhost:5173", "http://127.0.0.1:5173"]', out
  end

  def test_e2e_mode_enabled_is_opt_in_only
    refute E2eDbSafetyGuard.e2e_mode_enabled?(env: {})
    refute E2eDbSafetyGuard.e2e_mode_enabled?(env: { 'BHOJAN_BILL_E2E_MODE' => '0' })
    refute E2eDbSafetyGuard.e2e_mode_enabled?(env: { 'BHOJAN_BILL_E2E_MODE' => 'false' })
    assert E2eDbSafetyGuard.e2e_mode_enabled?(env: { 'BHOJAN_BILL_E2E_MODE' => '1' })
    assert E2eDbSafetyGuard.e2e_mode_enabled?(env: { 'BHOJAN_BILL_E2E_MODE' => 'true' })
  end
end
