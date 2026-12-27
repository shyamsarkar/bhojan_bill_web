# frozen_string_literal: true

ENV['RAILS_ENV'] ||= 'test'
require_relative '../config/environment'
require 'rails/test_help'

db_name = ActiveRecord::Base.connection.current_database
unless db_name.end_with?('_test')
  raise "Refusing to run test suite against non-test database: #{db_name.inspect}"
end

module TestDataHelpers
  def create_tenant_fixture(name: 'Test Tenant')
    tenant = Tenant.create!(name: name, status: :active)
    ActsAsTenant.with_tenant(tenant) do
      category = Category.create!(name: "#{name} Starters", status: :active)
      product = Product.create!(
        name: "#{name} Paneer Tikka",
        unit: 'plate',
        price: 250.00,
        gst_rate: 5.0,
        is_available: true,
        is_veg: true,
        category: category
      )
      table = DiningTable.create!(name: 'T1', status: :free)
      { tenant: tenant, category: category, product: product, table: table }
    end
  end

  def create_actor(tenant:, role:, email:)
    user = User.create!(
      email: email,
      password: 'password123',
      password_confirmation: 'password123',
      first_name: role.to_s.capitalize,
      last_name: 'Test',
      is_active: true
    )
    membership = Membership.create!(user: user, tenant: tenant, role: role)
    token = JwtService.encode(membership)
    {
      user: user,
      membership: membership,
      headers: {
        'Authorization' => "Bearer #{token}",
        'Content-Type' => 'application/json'
      }
    }
  end

  def create_draft_order(tenant:, user:, dining_table:)
    ActsAsTenant.with_tenant(tenant) do
      order = Order.create!(
        user: user,
        dining_table: dining_table,
        status: :draft,
        order_type: :dine_in,
        total: 0.0
      )
      dining_table.update!(status: :occupied, current_order_id: order.id)
      order
    end
  end
end

class ActiveSupport::TestCase
  include TestDataHelpers
  self.use_transactional_tests = true
end

class ActionDispatch::IntegrationTest
  include TestDataHelpers

  def setup
    super
    host! 'localhost'
  end

  def parsed_response_body
    JSON.parse(response.body)
  end
end
