# frozen_string_literal: true

require 'test_helper'

class ProductAndOrderItemTest < ActiveSupport::TestCase
  setup do
    @fixture = create_tenant_fixture(name: 'Model Tenant')
    @tenant = @fixture[:tenant]
    @category = @fixture[:category]
    @product = @fixture[:product]
    @table = @fixture[:table]
    @actor = create_actor(tenant: @tenant, role: :waiter, email: 'model_waiter@example.com')
    @order = create_draft_order(tenant: @tenant, user: @actor[:user], dining_table: @table)
  end

  test 'product requires unit and validates price and gst_rate bounds' do
    ActsAsTenant.with_tenant(@tenant) do
      missing_unit = Product.new(name: 'No Unit', price: 50, gst_rate: 5, category: @category)
      assert_not missing_unit.valid?
      assert missing_unit.errors[:unit].any?

      blank_unit = Product.new(name: 'Blank Unit', unit: '   ', price: 50, gst_rate: 5, category: @category)
      assert_not blank_unit.valid?
      assert blank_unit.errors[:unit].any?

      negative_price = Product.new(name: 'Neg Price', unit: 'pcs', price: -0.01, gst_rate: 5, category: @category)
      assert_not negative_price.valid?
      assert negative_price.errors[:price].any?

      [-1, 100.01].each do |bad_gst|
        item = Product.new(name: "Bad GST #{bad_gst}", unit: 'pcs', price: 10, gst_rate: bad_gst, category: @category)
        assert_not item.valid?, "Expected gst_rate=#{bad_gst} to be invalid"
        assert item.errors[:gst_rate].any?
      end

      [0, 7.5, 100].each do |valid_gst|
        item = Product.new(name: "Good GST #{valid_gst}", unit: 'pcs', price: 10, gst_rate: valid_gst, category: @category)
        assert item.valid?, "Expected gst_rate=#{valid_gst} to be valid: #{item.errors.full_messages}"
      end
    end
  end

  test 'order item rejects zero quantity on create and invalid gst_rate' do
    ActsAsTenant.with_tenant(@tenant) do
      zero_qty = OrderItem.new(tenant: @tenant, order: @order, product: @product,
                               name: @product.name, quantity: 0, price: 100, gst_rate: 5)
      assert_not zero_qty.valid?
      assert_includes zero_qty.errors[:quantity], 'must be greater than 0'

      [-0.5, 100.01, 120].each do |bad_gst|
        item = OrderItem.new(tenant: @tenant, order: @order, product: @product,
                             name: @product.name, quantity: 1, price: 100, gst_rate: bad_gst)
        assert_not item.valid?, "Expected OrderItem gst_rate=#{bad_gst} to be invalid"
        assert item.errors[:gst_rate].any?
      end
    end
  end

  test 'kot-sent order item blocks changes to product, name, quantity, price, gst_rate and destroy' do
    ActsAsTenant.with_tenant(@tenant) do
      other_product = Product.create!(name: 'Alt Dish', unit: 'bowl', price: 120, gst_rate: 5,
                                      is_available: true, category: @category)
      item = OrderService.add_item_to_order!(@order, @product, 2)
      OrderService.transition_to_active!(@order)
      item.reload

      assert_not item.update(product_id: other_product.id)
      item.reload
      assert_not item.update(name: 'Tampered Name')
      item.reload
      assert_not item.update(quantity: 1)
      item.reload
      assert_not item.update(price: 1.00)
      item.reload
      assert_not item.update(gst_rate: 0.0)
      item.reload
      assert_not item.destroy

      assert_equal @product.id, item.reload.product_id
      assert_equal @product.name, item.name
      assert_equal 2, item.quantity
      assert_equal BigDecimal('250.00'), item.price
      assert_equal BigDecimal('5.00'), item.gst_rate
    end
  end

  test 'previously sent order item can still be reduced to zero via cancellation' do
    ActsAsTenant.with_tenant(@tenant) do
      item = OrderService.add_item_to_order!(@order, @product, 2)
      OrderService.transition_to_active!(@order)
      OrderService.cancel_item!(item.reload, 2, 'Guest cancelled', @actor[:user].email)

      assert_equal 0, item.reload.quantity
      assert_equal @product.name, item.name
    end
  end
end
