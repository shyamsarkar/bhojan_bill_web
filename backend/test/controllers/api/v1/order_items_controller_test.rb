# frozen_string_literal: true

require 'test_helper'

class Api::V1::OrderItemsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @fixture_a = create_tenant_fixture(name: 'OI Tenant A')
    @fixture_b = create_tenant_fixture(name: 'OI Tenant B')
    @tenant_a = @fixture_a[:tenant]
    @cat_a = @fixture_a[:category]
    @product_a = @fixture_a[:product]
    @table_a = @fixture_a[:table]
    @product_b = @fixture_b[:product]

    ActsAsTenant.with_tenant(@tenant_a) do
      @unavailable_product = Product.create!(
        name: 'Sold Out Soup', unit: 'bowl', price: 150.0, gst_rate: 5.0,
        is_available: false, is_veg: true, category: @cat_a
      )
    end

    @owner = create_actor(tenant: @tenant_a, role: :owner, email: 'oi_owner@example.com')
    @cashier = create_actor(tenant: @tenant_a, role: :cashier, email: 'oi_cashier@example.com')
    @waiter = create_actor(tenant: @tenant_a, role: :waiter, email: 'oi_waiter@example.com')
    @order = create_draft_order(tenant: @tenant_a, user: @waiter[:user], dining_table: @table_a)
  end

  test 'ignores client-supplied price and gst for waiter, cashier and owner' do
    [@waiter, @cashier, @owner].each_with_index do |actor, idx|
      post '/api/v1/order_items',
           params: {
             order_id: @order.id,
             order_item: { product_id: @product_a.id, quantity: 1, price: 0.01, gst_rate: 0.0, notes: "by-#{idx}" }
           },
           headers: actor[:headers],
           as: :json

      assert_response :created
      assert_includes response.media_type, 'application/json'
      assert_equal BigDecimal('250.00'), BigDecimal(parsed_response_body['price'])
      assert_equal BigDecimal('5.00'), BigDecimal(parsed_response_body['gst_rate'])
    end
  end

  test 'creates order item via dining_table_id on a free table as draft and reuses existing order' do
    free_table = ActsAsTenant.with_tenant(@tenant_a) { DiningTable.create!(name: 'Free T9', status: :free) }

    post '/api/v1/order_items',
         params: { dining_table_id: free_table.id, order_item: { product_id: @product_a.id, quantity: 2 } },
         headers: @waiter[:headers],
         as: :json

    assert_response :created
    created_order = Order.find(parsed_response_body['order_id'])
    assert created_order.draft?
    assert_equal 'dine_in', created_order.order_type
    assert_equal created_order.id, free_table.reload.current_order_id
    assert free_table.occupied?

    # Reusing the same dining_table_id appends to the active/draft order instead of creating another
    ActsAsTenant.with_tenant(@tenant_a) { OrderService.transition_to_active!(created_order) }
    post '/api/v1/order_items',
         params: { dining_table_id: free_table.id, order_item: { product_id: @product_a.id, quantity: 1 } },
         headers: @waiter[:headers],
         as: :json

    assert_response :created
    assert_equal created_order.id, parsed_response_body['order_id']
    assert created_order.reload.active?
  end

  test 'creates order item via order_id without changing draft order status' do
    post '/api/v1/order_items',
         params: { order_id: @order.id, order_item: { product_id: @product_a.id, quantity: 1 } },
         headers: @waiter[:headers],
         as: :json

    assert_response :created
    assert_equal @order.id, parsed_response_body['order_id']
    assert @order.reload.draft?
  end

  test 'rejects cross-tenant product and unavailable product' do
    post '/api/v1/order_items',
         params: { order_id: @order.id, order_item: { product_id: @product_b.id, quantity: 1 } },
         headers: @waiter[:headers],
         as: :json
    assert_response :not_found

    post '/api/v1/order_items',
         params: { order_id: @order.id, order_item: { product_id: @unavailable_product.id, quantity: 1 } },
         headers: @waiter[:headers],
         as: :json
    assert_response :unprocessable_entity
    assert_match(/unavailable/i, response.body)
  end

  test 'rejects malformed non-hash order_item payloads with 422 instead of 500' do
    [nil, 'bad', 123, %w[a b], true].each do |bad_payload|
      post '/api/v1/order_items',
           params: { order_id: @order.id, order_item: bad_payload },
           headers: @waiter[:headers],
           as: :json
      assert_response :unprocessable_entity, "Expected 422 for order_item=#{bad_payload.inspect}"
      assert_match(/json object/i, response.body)
    end
  end

  test 'rejects missing, blank, malformed, fractional, zero, negative and overflow quantities' do
    bad_quantities = [nil, '', '   ', 'abc', '1.5', 1.5, 0, -1, '-2', true,
                      OrderService::MAX_POSTGRES_INT + 1, '9999999999999']

    bad_quantities.each do |bad_qty|
      item_params = { product_id: @product_a.id }
      item_params[:quantity] = bad_qty unless bad_qty.nil?

      post '/api/v1/order_items',
           params: { order_id: @order.id, order_item: item_params },
           headers: @waiter[:headers],
           as: :json
      assert_response :unprocessable_entity, "Expected 422 on create for qty=#{bad_qty.inspect}: #{response.body}"
    end
    assert_equal 0, @order.order_items.count

    item = ActsAsTenant.with_tenant(@tenant_a) { OrderService.add_item_to_order!(@order, @product_a, 2) }
    bad_quantities.each do |bad_qty|
      patch "/api/v1/order_items/#{item.id}",
            params: { quantity: bad_qty },
            headers: @waiter[:headers],
            as: :json
      assert_response :unprocessable_entity, "Expected 422 on update for qty=#{bad_qty.inspect}: #{response.body}"
    end
    assert_equal 2, item.reload.quantity

    patch "/api/v1/order_items/#{item.id}",
          params: { quantity: 5 },
          headers: @waiter[:headers],
          as: :json
    assert_response :ok
    assert_equal 5, item.reload.quantity
  end

  test 'delete removes unsent items and blocks deletion of kot-sent items' do
    unsent = ActsAsTenant.with_tenant(@tenant_a) { OrderService.add_item_to_order!(@order, @product_a, 2) }
    delete "/api/v1/order_items/#{unsent.id}", headers: @waiter[:headers]
    assert_response :ok
    assert_equal 0, @order.reload.order_items.count
    assert_equal BigDecimal('0.0'), @order.total

    sent = ActsAsTenant.with_tenant(@tenant_a) do
      oi = OrderService.add_item_to_order!(@order, @product_a, 2)
      OrderService.transition_to_active!(@order)
      oi.reload
    end
    delete "/api/v1/order_items/#{sent.id}", headers: @waiter[:headers]
    assert_response :unprocessable_entity
    assert_match(/immutable|cannot be deleted/i, response.body)
    assert OrderItem.exists?(sent.id)
  end

  test 'cancel rejects invalid quantities and supports full cancellation to zero with negative kot' do
    sent = ActsAsTenant.with_tenant(@tenant_a) do
      oi = OrderService.add_item_to_order!(@order, @product_a, 2)
      OrderService.transition_to_active!(@order)
      oi.reload
    end

    [nil, '', 'abc', 0, -1, 1.5, '9999999999999'].each do |bad_qty|
      post "/api/v1/order_items/#{sent.id}/cancel",
           params: { quantity: bad_qty, reason: 'test' },
           headers: @cashier[:headers],
           as: :json
      assert_response :unprocessable_entity
    end

    post "/api/v1/order_items/#{sent.id}/cancel",
         params: { quantity: 2, reason: 'Guest changed mind' },
         headers: @cashier[:headers],
         as: :json
    assert_response :ok
    assert_equal 0, sent.reload.quantity
    assert_equal 0, @order.reload.total
    assert_equal(-2, KotItem.where(product: @product_a).order(:id).last.quantity)
  end
end
