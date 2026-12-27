# frozen_string_literal: true

require 'test_helper'

class OrderServiceTest < ActiveSupport::TestCase
  setup do
    @fixture_a = create_tenant_fixture(name: 'Service Tenant A')
    @fixture_b = create_tenant_fixture(name: 'Service Tenant B')
    @tenant_a = @fixture_a[:tenant]
    @product_a = @fixture_a[:product]
    @table_a = @fixture_a[:table]
    @product_b = @fixture_b[:product]
    @waiter = create_actor(tenant: @tenant_a, role: :waiter, email: 'svc_waiter@example.com')
    @order = create_draft_order(tenant: @tenant_a, user: @waiter[:user], dining_table: @table_a)
  end

  test 'add_item_to_order rejects cross-tenant product' do
    ActsAsTenant.with_tenant(@tenant_a) do
      err = assert_raises(OrderService::ServiceError) do
        OrderService.add_item_to_order!(@order, @product_b, 1)
      end
      assert_match(/tenant/i, err.message)
    end
  end

  test 'unavailable product cannot be added or increased and historical item remains intact' do
    ActsAsTenant.with_tenant(@tenant_a) do
      item = OrderService.add_item_to_order!(@order, @product_a, 1)
      @product_a.update!(is_available: false)

      err = assert_raises(OrderService::ServiceError) do
        OrderService.add_item_to_order!(@order, @product_a, 1)
      end
      assert_match(/unavailable/i, err.message)
      assert_equal 1, item.reload.quantity
      assert_equal BigDecimal('250.00'), item.price
    end
  end

  test 'parse_positive_integer rejects invalid values and integer overflow' do
    assert_equal 1, OrderService.parse_positive_integer!(1)
    assert_equal 42, OrderService.parse_positive_integer!(' 42 ')
    assert_equal OrderService::MAX_POSTGRES_INT, OrderService.parse_positive_integer!(OrderService::MAX_POSTGRES_INT)

    [nil, '', '   ', 'abc', '1.5', '+1', 1.5, 0, -1, '-5', true,
     OrderService::MAX_POSTGRES_INT + 1, '9999999999999'].each do |bad_value|
      assert_raises(OrderService::ServiceError, "Expected rejection for #{bad_value.inspect}") do
        OrderService.parse_positive_integer!(bad_value, 'Quantity')
      end
    end
  end

  test 'add_item_to_order prevents integer overflow when merging quantities' do
    ActsAsTenant.with_tenant(@tenant_a) do
      free_product = Product.create!(name: 'Water Refill', unit: 'glass', price: 0.0, gst_rate: 0.0,
                                     is_available: true, category: @fixture_a[:category])
      item = OrderService.add_item_to_order!(@order, free_product, OrderService::MAX_POSTGRES_INT)
      err = assert_raises(OrderService::ServiceError) do
        OrderService.add_item_to_order!(@order, free_product, 1)
      end
      assert_match(/must not exceed/i, err.message)
      assert_equal OrderService::MAX_POSTGRES_INT, item.reload.quantity
    end
  end

  test 'snapshots remain intact after catalog updates and merge splits distinct notes or snapshots' do
    ActsAsTenant.with_tenant(@tenant_a) do
      first = OrderService.add_item_to_order!(@order, @product_a, 2, '  less spicy  ')
      merged = OrderService.add_item_to_order!(@order, @product_a, 1, 'less spicy')
      assert_equal first.id, merged.id
      assert_equal 3, first.reload.quantity
      assert_equal 'less spicy', first.notes

      different_note = OrderService.add_item_to_order!(@order, @product_a, 1, 'extra onion')
      assert_not_equal first.id, different_note.id
      assert_equal 'extra onion', different_note.notes

      original_name = @product_a.name
      @product_a.update!(name: 'Renamed Paneer Tikka', price: 320.00, gst_rate: 12.0)

      new_snapshot = OrderService.add_item_to_order!(@order, @product_a, 1, 'less spicy')
      assert_not_equal first.id, new_snapshot.id

      first.reload
      assert_equal original_name, first.name
      assert_equal BigDecimal('250.00'), first.price
      assert_equal BigDecimal('5.00'), first.gst_rate

      assert_equal 'Renamed Paneer Tikka', new_snapshot.name
      assert_equal BigDecimal('320.00'), new_snapshot.price
      assert_equal BigDecimal('12.00'), new_snapshot.gst_rate
    end
  end

  test 'legacy blank notes merge consistently with nil and whitespace notes without duplicates' do
    ActsAsTenant.with_tenant(@tenant_a) do
      legacy = OrderService.add_item_to_order!(@order, @product_a, 1)
      legacy.update_column(:notes, '')

      merged_nil = OrderService.add_item_to_order!(@order, @product_a, 2, nil)
      merged_ws = OrderService.add_item_to_order!(@order, @product_a, 1, '   ')

      assert_equal legacy.id, merged_nil.id
      assert_equal legacy.id, merged_ws.id
      assert_equal 4, legacy.reload.quantity
      assert_equal 1, @order.order_items.count
    end
  end

  test 'merge_tables preserves distinct notes and snapshots while consolidating matching blank notes' do
    ActsAsTenant.with_tenant(@tenant_a) do
      source_table = DiningTable.create!(name: 'T2', status: :free)
      source_order = create_draft_order(tenant: @tenant_a, user: @waiter[:user], dining_table: source_table)

      target_blank = OrderService.add_item_to_order!(@order, @product_a, 1)
      target_blank.update_column(:notes, '')
      OrderService.add_item_to_order!(@order, @product_a, 1, 'no onion')

      OrderService.add_item_to_order!(source_order, @product_a, 2, nil)
      OrderService.add_item_to_order!(source_order, @product_a, 1, 'extra spicy')

      @product_a.update!(price: 290.00, gst_rate: 18.0)
      OrderService.add_item_to_order!(source_order, @product_a, 1, 'no onion')

      OrderService.merge_tables!(source_table, @table_a)

      items = @order.reload.order_items.order(:id)
      assert_equal 4, items.size
      assert_equal 3, target_blank.reload.quantity
      assert_equal ['no onion', 'extra spicy', 'no onion'], items.where.not(id: target_blank.id).pluck(:notes)
      assert_equal [BigDecimal('250.00'), BigDecimal('250.00'), BigDecimal('290.00')],
                   items.where.not(id: target_blank.id).pluck(:price)
    end
  end

  test 'transition_to_active and complete_payment reject zero-quantity unsent items' do
    ActsAsTenant.with_tenant(@tenant_a) do
      item = OrderService.add_item_to_order!(@order, @product_a, 1)
      item.update_column(:quantity, 0)

      err_kot = assert_raises(OrderService::ServiceError) do
        OrderService.transition_to_active!(@order)
      end
      assert_match(/zero or negative/i, err_kot.message)
      assert_equal 0, KotItem.count

      err_pay = assert_raises(OrderService::ServiceError) do
        OrderService.complete_payment!(@order, :cash)
      end
      assert_match(/zero or negative/i, err_pay.message)
      assert_equal 0, KotItem.count
      assert @order.reload.draft?
    end
  end

  test 'cancel_item creates negative kot item and recalculates order totals' do
    ActsAsTenant.with_tenant(@tenant_a) do
      item = OrderService.add_item_to_order!(@order, @product_a, 3)
      OrderService.transition_to_active!(@order)
      OrderService.cancel_item!(item.reload, 2, 'Wrong order', @waiter[:user].email)

      assert_equal 1, item.reload.quantity
      assert_equal BigDecimal('250.00'), @order.reload.subtotal
      neg_kot_item = KotItem.where(product: @product_a).order(:id).last
      assert_equal(-2, neg_kot_item.quantity)
    end
  end

  test 'cancel_item clamps fixed discount when reduced subtotal falls below discount' do
    ActsAsTenant.with_tenant(@tenant_a) do
      item = OrderService.add_item_to_order!(@order, @product_a, 2) # subtotal 500
      @order.discount = BigDecimal('400.00')
      @order.recalculate_totals!
      OrderService.transition_to_active!(@order)

      OrderService.cancel_item!(item.reload, 1, 'One cancelled', @waiter[:user].email)
      @order.reload
      assert_equal BigDecimal('250.00'), @order.subtotal
      assert_equal BigDecimal('250.00'), @order.discount
      assert_equal BigDecimal('0.00'), @order.tax
      assert_equal BigDecimal('0.00'), @order.total
    end
  end

  test 'merge_tables sums fixed discount and service charge and clamps combined discount' do
    ActsAsTenant.with_tenant(@tenant_a) do
      source_table = DiningTable.create!(name: 'T3', status: :free)
      source_order = create_draft_order(tenant: @tenant_a, user: @waiter[:user], dining_table: source_table)

      OrderService.add_item_to_order!(@order, @product_a, 1) # 250
      @order.discount = BigDecimal('200.00')
      @order.service_charge = BigDecimal('20.00')
      @order.recalculate_totals!

      OrderService.add_item_to_order!(source_order, @product_a, 1) # 250
      source_order.discount = BigDecimal('250.00')
      source_order.service_charge = BigDecimal('30.00')
      source_order.recalculate_totals!

      OrderService.merge_tables!(source_table, @table_a)

      @order.reload
      source_order.reload
      assert_equal BigDecimal('500.00'), @order.subtotal
      assert_equal BigDecimal('450.00'), @order.discount
      assert_equal BigDecimal('50.00'), @order.service_charge
      assert_equal BigDecimal('5.00'), @order.tax # (500 - 450 + 50) * 5%
      assert_equal BigDecimal('105.00'), @order.total
      assert source_order.cancelled?
      assert_equal BigDecimal('0.00'), source_order.total
    end
  end

  test 'merge_tables clamps combined discount to combined subtotal when exceeding' do
    ActsAsTenant.with_tenant(@tenant_a) do
      source_table = DiningTable.create!(name: 'T4', status: :free)
      source_order = create_draft_order(tenant: @tenant_a, user: @waiter[:user], dining_table: source_table)

      OrderService.add_item_to_order!(@order, @product_a, 1)
      @order.update_column(:discount, 250)
      OrderService.add_item_to_order!(source_order, @product_a, 1)
      source_order.update_column(:discount, 250)

      # Ensure clamping works when subtotal shrinks on one side
      source_order.update_column(:discount, 300)
      OrderService.merge_tables!(source_table, @table_a)

      @order.reload
      assert_equal BigDecimal('500.00'), @order.subtotal
      assert_equal BigDecimal('500.00'), @order.discount
      assert_equal BigDecimal('0.00'), @order.total
    end
  end

  test 'merge_tables rejects mismatched gst_applicable snapshots and rolls back atomically' do
    ActsAsTenant.with_tenant(@tenant_a) do
      source_table = DiningTable.create!(name: 'T5', status: :free)
      source_order = Order.create!(user: @waiter[:user], dining_table: source_table, status: :draft,
                                   order_type: :dine_in, total: 0, gst_applicable: false)
      source_table.update!(status: :occupied, current_order_id: source_order.id)

      OrderService.add_item_to_order!(@order, @product_a, 1)
      source_item = OrderService.add_item_to_order!(source_order, @product_a, 1)

      err = assert_raises(OrderService::ServiceError) do
        OrderService.merge_tables!(source_table, @table_a)
      end
      assert_match(/different GST/i, err.message)
      assert source_order.reload.draft?
      assert_equal source_order.id, source_item.reload.order_id
      assert_equal source_order.id, source_table.reload.current_order_id
      assert_equal 1, @order.reload.order_items.count
    end
  end
end
