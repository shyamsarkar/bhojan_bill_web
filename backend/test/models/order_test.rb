# frozen_string_literal: true

require 'test_helper'

class OrderTest < ActiveSupport::TestCase
  setup do
    @fixture = create_tenant_fixture(name: 'Order Fin Tenant')
    @tenant = @fixture[:tenant]
    @category = @fixture[:category]
    @product = @fixture[:product] # price 250, gst 5%
    @table = @fixture[:table]
    @actor = create_actor(tenant: @tenant, role: :cashier, email: 'order_fin@example.com')
    ActsAsTenant.with_tenant(@tenant) do
      @restaurant_info = RestaurantInfo.create!(name: 'Fin Cafe', gst_applicable: true)
    end
  end

  def build_order(price:, qty: 1, gst_rate: 5, discount: 0, service_charge: 0, gst_applicable: nil)
    ActsAsTenant.with_tenant(@tenant) do
      prod = Product.create!(name: "Item #{SecureRandom.hex(4)}", unit: 'plate', price: price,
                             gst_rate: gst_rate, is_available: true, category: @category)
      attrs = { user: @actor[:user], dining_table: @table, status: :draft, order_type: :dine_in, total: 0 }
      attrs[:gst_applicable] = gst_applicable unless gst_applicable.nil?
      order = Order.create!(attrs)
      OrderService.add_item_to_order!(order, prod, qty)
      order.discount = discount
      order.service_charge = service_charge
      order.recalculate_totals!
      order.reload
    end
  end

  def assert_reconciliation(order)
    lhs = order.subtotal - order.discount + order.service_charge + order.tax + order.round_off
    assert_equal order.total, lhs,
                 "Reconciliation failed: #{order.subtotal} - #{order.discount} + #{order.service_charge} + #{order.tax} + #{order.round_off} != #{order.total}"
  end

  test 'fixed discount and service charge with gst disabled matches 500/500/50 -> 50' do
    order = build_order(price: 500, qty: 1, gst_rate: 5, discount: 500, service_charge: 50, gst_applicable: false)
    assert_equal BigDecimal('500.00'), order.subtotal
    assert_equal BigDecimal('500.00'), order.discount
    assert_equal BigDecimal('50.00'), order.service_charge
    assert_equal BigDecimal('0.00'), order.tax
    assert_equal BigDecimal('0.00'), order.round_off
    assert_equal BigDecimal('50.00'), order.total
    assert_reconciliation(order)
  end

  test 'fixed discount and service charge preserve proportional blended gst' do
    order = build_order(price: 1000, qty: 1, gst_rate: 5, discount: 100, service_charge: 50, gst_applicable: true)
    assert_equal BigDecimal('1000.00'), order.subtotal
    assert_equal BigDecimal('100.00'), order.discount
    assert_equal BigDecimal('50.00'), order.service_charge
    assert_equal BigDecimal('47.50'), order.tax
    assert_equal BigDecimal('0.50'), order.round_off
    assert_equal BigDecimal('998.00'), order.total
    assert_reconciliation(order)
  end

  test 'service charge may exceed subtotal and decimal inputs reconcile accurately' do
    order = build_order(price: 250, qty: 2, gst_rate: 0, discount: '12.50', service_charge: '7.25',
                        gst_applicable: false)
    assert_equal BigDecimal('500.00'), order.subtotal
    assert_equal BigDecimal('12.50'), order.discount
    assert_equal BigDecimal('7.25'), order.service_charge
    assert_equal BigDecimal('0.25'), order.round_off
    assert_equal BigDecimal('495.00'), order.total
    assert_reconciliation(order)

    high_sc = build_order(price: 100, qty: 1, gst_rate: 0, discount: 0, service_charge: 200, gst_applicable: false)
    assert_equal BigDecimal('300.00'), high_sc.total
    assert_reconciliation(high_sc)
  end

  test 'discount cannot exceed eligible subtotal' do
    ActsAsTenant.with_tenant(@tenant) do
      order = create_draft_order(tenant: @tenant, user: @actor[:user], dining_table: @table)
      OrderService.add_item_to_order!(order, @product, 2) # subtotal 500
      order.discount = BigDecimal('500.01')
      err = assert_raises(OrderService::ServiceError) { order.recalculate_totals! }
      assert_match(/cannot exceed/i, err.message)
      assert_equal BigDecimal('0.00'), order.reload.discount
    end
  end

  test 'mixed zero-gst and taxable items compute weighted blended gst and reconcile' do
    ActsAsTenant.with_tenant(@tenant) do
      zero_prod = Product.create!(name: 'Plain Water', unit: 'bottle', price: 100, gst_rate: 0,
                                  is_available: true, category: @category)
      tax_prod = Product.create!(name: 'Snack', unit: 'plate', price: 100, gst_rate: 5,
                                 is_available: true, category: @category)
      order = create_draft_order(tenant: @tenant, user: @actor[:user], dining_table: @table)
      OrderService.add_item_to_order!(order, zero_prod, 1)
      OrderService.add_item_to_order!(order, tax_prod, 1)
      order.discount = BigDecimal('33.33')
      order.service_charge = BigDecimal('11.11')
      order.recalculate_totals!
      order.reload

      assert_equal BigDecimal('200.00'), order.subtotal
      assert_equal BigDecimal('4.44'), order.tax # (177.78 * 5/200) = 4.4445 -> 4.44
      assert_reconciliation(order)
    end
  end

  test 'restaurant gst_applicable is snapshotted at order creation and insulated from later changes' do
    ActsAsTenant.with_tenant(@tenant) do
      @restaurant_info.update!(gst_applicable: false)
      non_gst_order = create_draft_order(tenant: @tenant, user: @actor[:user], dining_table: @table)
      OrderService.add_item_to_order!(non_gst_order, @product, 1) # product has 5% gst_rate
      assert_equal false, non_gst_order.gst_applicable
      assert_equal BigDecimal('0.00'), non_gst_order.tax

      @restaurant_info.update!(gst_applicable: true)
      table2 = DiningTable.create!(name: 'T2', status: :free)
      gst_order = create_draft_order(tenant: @tenant, user: @actor[:user], dining_table: table2)
      OrderService.add_item_to_order!(gst_order, @product, 1)
      assert_equal true, gst_order.gst_applicable
      assert_equal BigDecimal('12.50'), gst_order.tax

      # Toggling restaurant setting back off must NOT affect existing gst_order
      @restaurant_info.update!(gst_applicable: false)
      gst_order.recalculate_totals!
      assert_equal true, gst_order.reload.gst_applicable
      assert_equal BigDecimal('12.50'), gst_order.tax

      # Existing non_gst_order remains tax-free too
      non_gst_order.recalculate_totals!
      assert_equal BigDecimal('0.00'), non_gst_order.reload.tax
    end
  end

  test 'parse_monetary_amount validates finite non-negative bounds' do
    assert_equal BigDecimal('12.50'), Order.parse_monetary_amount!('12.5', 'Discount')
    assert_equal BigDecimal('0.00'), Order.parse_monetary_amount!(0, 'Discount')
    assert_equal BigDecimal('19.99'), Order.parse_monetary_amount!(19.99, 'Discount')

    [-1, '-0.01', 'abc', '', nil, Float::NAN, Float::INFINITY, true,
     Order::MAX_MONETARY_AMOUNT + 1, '100000000.00'].each do |bad|
      assert_raises(OrderService::ServiceError, "Expected rejection for #{bad.inspect}") do
        Order.parse_monetary_amount!(bad, 'Discount')
      end
    end
  end

  test 'finalized order rejects direct model updates and recalculate_totals' do
    ActsAsTenant.with_tenant(@tenant) do
      order = create_draft_order(tenant: @tenant, user: @actor[:user], dining_table: @table)
      OrderService.add_item_to_order!(order, @product, 1)
      OrderService.complete_payment!(order, :cash)

      assert_not order.reload.update(discount: 10)
      assert_raises(OrderService::ServiceError) { order.recalculate_totals! }

      new_item = OrderItem.new(tenant: @tenant, order: order, product: @product,
                               name: @product.name, quantity: 1, price: 250, gst_rate: 5)
      assert_not new_item.valid?
    end
  end
end
