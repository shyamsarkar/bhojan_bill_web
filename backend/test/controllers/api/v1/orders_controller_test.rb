# frozen_string_literal: true

require 'test_helper'

class Api::V1::OrdersControllerTest < ActionDispatch::IntegrationTest
  setup do
    @fixture_a = create_tenant_fixture(name: 'Ord Tenant A')
    @fixture_b = create_tenant_fixture(name: 'Ord Tenant B')
    @tenant_a = @fixture_a[:tenant]
    @product_a = @fixture_a[:product] # 250, 5% GST
    @table_a = @fixture_a[:table]
    @cashier = create_actor(tenant: @tenant_a, role: :cashier, email: 'ord_cashier@example.com')
    @other_owner = create_actor(tenant: @fixture_b[:tenant], role: :owner, email: 'ord_other@example.com')
    @order = create_draft_order(tenant: @tenant_a, user: @cashier[:user], dining_table: @table_a)
    ActsAsTenant.with_tenant(@tenant_a) { OrderService.add_item_to_order!(@order, @product_a, 2) } # subtotal 500
  end

  test 'update applies fixed discount and service charge and returns consistent decimal strings' do
    patch "/api/v1/orders/#{@order.id}",
          params: { discount: 100, service_charge: 50 },
          headers: @cashier[:headers],
          as: :json

    assert_response :ok
    body = parsed_response_body
    assert_equal '500.00', body['subtotal']
    assert_equal '100.00', body['discount']
    assert_equal '50.00', body['service_charge']
    assert_equal '22.50', body['tax'] # (500 - 100 + 50) * 5%
    assert_equal '0.50', body['round_off']
    assert_equal '473.00', body['total'] # 472.50 rounds half_up to 473.00
    assert_equal true, body['gst_applicable']
    assert_not_nil body['order_date']
    assert_nil body['paid_at']
  end

  test 'update rejects client-supplied totals, excessive discount, negative and malformed values' do
    patch "/api/v1/orders/#{@order.id}",
          params: { discount: 0, total: 1, tax: 0, subtotal: 1 },
          headers: @cashier[:headers],
          as: :json
    assert_response :ok
    assert_equal '500.00', parsed_response_body['subtotal']
    assert_equal '25.00', parsed_response_body['tax']
    assert_equal '525.00', parsed_response_body['total']

    [500.01, -10, 'abc', '999999999.00'].each do |bad_discount|
      patch "/api/v1/orders/#{@order.id}",
            params: { discount: bad_discount },
            headers: @cashier[:headers],
            as: :json
      assert_response :unprocessable_entity, "Expected 422 for discount=#{bad_discount.inspect}: #{response.body}"
    end
  end

  test 'pay preserves saved discount and service charge when omitted and sets paid_at' do
    patch "/api/v1/orders/#{@order.id}",
          params: { discount: 50, service_charge: 20 },
          headers: @cashier[:headers],
          as: :json
    assert_response :ok

    post "/api/v1/orders/#{@order.id}/pay",
         params: { payment_mode: 'upi' },
         headers: @cashier[:headers],
         as: :json
    assert_response :ok
    body = parsed_response_body
    assert_equal 'completed', body['status']
    assert_equal 'upi', body['payment_mode']
    assert_equal '50.00', body['discount']
    assert_equal '20.00', body['service_charge']
    assert_equal '23.50', body['tax'] # (500 - 50 + 20) * 5%
    assert_equal '494.00', body['total']
    assert_not_nil body['paid_at']
  end

  test 'pay rejects invalid payment mode and does not set paid_at' do
    [nil, '', 'bitcoin', 'none'].each do |bad_mode|
      post "/api/v1/orders/#{@order.id}/pay",
           params: { payment_mode: bad_mode },
           headers: @cashier[:headers],
           as: :json
      assert_response :unprocessable_entity
      assert_nil @order.reload.paid_at
      assert_not @order.completed?
    end
  end

  test 'completed and cancelled orders cannot be mutated via update, pay or cancel' do
    post "/api/v1/orders/#{@order.id}/pay",
         params: { payment_mode: 'cash' },
         headers: @cashier[:headers],
         as: :json
    assert_response :ok
    saved_total = @order.reload.total

    patch "/api/v1/orders/#{@order.id}",
          params: { discount: 100 },
          headers: @cashier[:headers],
          as: :json
    assert_response :unprocessable_entity
    assert_equal saved_total, @order.reload.total

    post "/api/v1/orders/#{@order.id}/pay",
         params: { payment_mode: 'card' },
         headers: @cashier[:headers],
         as: :json
    assert_response :unprocessable_entity

    post "/api/v1/orders/#{@order.id}/cancel",
         params: { reason: 'Too late' },
         headers: @cashier[:headers],
         as: :json
    assert_response :unprocessable_entity
  end

  test 'index rejects unknown status filter and enforces tenant isolation' do
    get '/api/v1/orders', params: { status: 'bogus_status' }, headers: @cashier[:headers]
    assert_response :unprocessable_entity

    get "/api/v1/orders/#{@order.id}", headers: @other_owner[:headers]
    assert_response :not_found
  end

  test 'index returns aggregated item_count for orders with and without items without leaking tenants' do
    empty_parcel = ActsAsTenant.with_tenant(@tenant_a) do
      Order.create!(user: @cashier[:user], status: :draft, order_type: :parcel, total: 0.0)
    end
    filled_parcel = ActsAsTenant.with_tenant(@tenant_a) do
      ord = Order.create!(user: @cashier[:user], status: :draft, order_type: :parcel, total: 0.0)
      OrderService.add_item_to_order!(ord, @product_a, 3)
      ord
    end
    other_parcel = ActsAsTenant.with_tenant(@fixture_b[:tenant]) do
      ord = Order.create!(user: @other_owner[:user], status: :draft, order_type: :parcel, total: 0.0)
      OrderService.add_item_to_order!(ord, @fixture_b[:product], 5)
      ord
    end

    get '/api/v1/orders', params: { status: 'draft', order_type: 'parcel' }, headers: @cashier[:headers]
    assert_response :ok
    rows = parsed_response_body
    by_id = rows.index_by { |row| row['id'] }

    assert_equal 0, by_id.fetch(empty_parcel.id)['item_count']
    assert_equal 3, by_id.fetch(filled_parcel.id)['item_count']
    assert_nil by_id[other_parcel.id]
    assert_nil by_id[empty_parcel.id]['order_items']

    get '/api/v1/orders', params: { status: 'draft', order_type: 'dine_in' }, headers: @cashier[:headers]
    assert_response :ok
    dine_in_by_id = parsed_response_body.index_by { |row| row['id'] }
    assert_equal 2, dine_in_by_id.fetch(@order.id)['item_count']
  end
end
