# frozen_string_literal: true

require 'test_helper'

class Api::V1::ReportsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @fixture_a = create_tenant_fixture(name: 'Rep Tenant A')
    @fixture_b = create_tenant_fixture(name: 'Rep Tenant B')
    @tenant_a = @fixture_a[:tenant]
    @product_a = @fixture_a[:product] # 250, 5% GST
    @table_a = @fixture_a[:table]
    @manager = create_actor(tenant: @tenant_a, role: :manager, email: 'rep_mgr@example.com')
    @cashier = create_actor(tenant: @tenant_a, role: :cashier, email: 'rep_cashier@example.com')
  end

  test 'reports aggregate fixed discounts, service charges, tax and business date accurately' do
    today = Date.new(2026, 12, 20)
    older = Date.new(2026, 11, 1)

    ActsAsTenant.with_tenant(@tenant_a) do
      order1 = create_draft_order(tenant: @tenant_a, user: @manager[:user], dining_table: @table_a)
      order1.update!(order_date: today)
      OrderService.add_item_to_order!(order1, @product_a, 2) # subtotal 500
      OrderService.complete_payment!(order1, :cash, discount: 100, service_charge: 50)
      # taxable 450, tax 22.50, round_off +0.50, total 473.00 (472.50 half_up)

      t2 = DiningTable.create!(name: 'T2', status: :free)
      order2 = create_draft_order(tenant: @tenant_a, user: @manager[:user], dining_table: t2)
      order2.update!(order_date: older)
      OrderService.add_item_to_order!(order2, @product_a, 1)
      OrderService.complete_payment!(order2, :upi, discount: 10, service_charge: 5)
    end

    get '/api/v1/reports',
        params: { start_date: today.iso8601, end_date: today.iso8601 },
        headers: @manager[:headers]
    assert_response :ok
    body = parsed_response_body

    assert_equal 'order_date', body['date_range']['basis']
    assert_equal 'pre_discount_pre_tax_item_subtotal', body['category_sales_basis']
    assert_equal '473.00', body['metrics']['total_revenue']
    assert_equal 1, body['metrics']['total_orders']
    assert_equal '22.50', body['metrics']['total_tax']
    assert_equal '100.00', body['metrics']['total_discount']
    assert_equal '50.00', body['metrics']['total_service_charge']

    assert_equal [{ 'category' => @fixture_a[:category].name, 'gross_sales' => '500.00' }], body['categories']
    assert_equal [{ 'mode' => 'CASH', 'revenue' => '473.00' }], body['payment_modes']
  end

  test 'rejects invalid date range and denies cashier access' do
    get '/api/v1/reports',
        params: { start_date: 'not-a-date' },
        headers: @manager[:headers]
    assert_response :unprocessable_entity

    get '/api/v1/reports',
        params: { start_date: '2026-12-20', end_date: '2026-12-10' },
        headers: @manager[:headers]
    assert_response :unprocessable_entity

    get '/api/v1/reports', headers: @cashier[:headers]
    assert_response :forbidden
  end
end
