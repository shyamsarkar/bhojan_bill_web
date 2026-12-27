# frozen_string_literal: true

class OrderService
  class ServiceError < StandardError; end

  MAX_POSTGRES_INT = 2_147_483_647

  def self.parse_positive_integer!(raw_value, field_name = 'Quantity')
    parsed = case raw_value
             when Integer
               raw_value
             when String
               stripped = raw_value.strip
               raise ServiceError, "#{field_name} must be a positive integer" unless stripped.match?(/\A\d+\z/)

               stripped.to_i
             else
               raise ServiceError, "#{field_name} must be a positive integer"
             end

    raise ServiceError, "#{field_name} must be greater than 0" unless parsed.positive?
    raise ServiceError, "#{field_name} must not exceed #{MAX_POSTGRES_INT}" if parsed > MAX_POSTGRES_INT

    parsed
  end

  def self.normalize_notes(notes)
    notes.to_s.strip.presence
  end

  def self.transition_to_active!(order)
    ActiveRecord::Base.transaction do
      order.lock!
      assert_order_mutable!(order)

      # Find all order items that have not been sent to the kitchen yet
      unsent_items = order.order_items.where(kot_id: nil)
      raise ServiceError, 'No unsent items to submit to kitchen' if unsent_items.empty?

      assert_positive_unsent_quantities!(unsent_items)

      kot = Kot.create!(
        tenant_id: order.tenant_id,
        order_id: order.id,
        status: :pending,
        print_count: 0
      )

      unsent_items.each do |item|
        KotItem.create!(
          tenant_id: order.tenant_id,
          kot_id: kot.id,
          product_id: item.product_id,
          quantity: item.quantity,
          notes: item.notes
        )
        item.bypass_kot_immutability = true
        item.update!(kot_id: kot.id)
      end

      order.status = :active if order.draft?
      order.dining_table&.update!(status: :occupied, current_order_id: order.id)
      order.recalculate_totals!
    end

    order
  end

  # Adds a product to an order using server-authoritative catalog price and GST rate.
  # Merge rule for unsent items: consolidates only when product_id, kot_id (nil),
  # snapshot price, snapshot gst_rate, and normalized notes all match. Otherwise,
  # creates a separate OrderItem line so notes and pricing snapshots are never lost.
  def self.add_item_to_order!(order, product, quantity, notes = nil)
    parsed_quantity = parse_positive_integer!(quantity, 'Quantity')
    normalized_notes = normalize_notes(notes)

    ActiveRecord::Base.transaction do
      order.lock!
      assert_order_mutable!(order)
      raise ServiceError, 'Product does not belong to this tenant' unless product && product.tenant_id == order.tenant_id
      raise ServiceError, "#{product.name} is currently unavailable" unless product.is_available?

      order_item = order.order_items.where(
        product_id: product.id,
        kot_id: nil,
        price: product.price,
        gst_rate: product.gst_rate
      ).find { |candidate| normalize_notes(candidate.notes) == normalized_notes }

      if order_item
        new_quantity = order_item.quantity + parsed_quantity
        raise ServiceError, "Quantity must not exceed #{MAX_POSTGRES_INT}" if new_quantity > MAX_POSTGRES_INT

        order_item.bypass_kot_immutability = true
        order_item.update!(quantity: new_quantity)
      else
        order_item = order.order_items.create!(
          tenant_id: order.tenant_id,
          product_id: product.id,
          name: product.name,
          price: product.price,
          quantity: parsed_quantity,
          gst_rate: product.gst_rate,
          notes: normalized_notes,
          kot_id: nil
        )
      end

      order.order_items.reload
      order.recalculate_totals!
      order_item
    end
  end

  def self.cancel_item!(order_item, quantity_to_cancel, reason, user_name)
    parsed_qty = parse_positive_integer!(quantity_to_cancel, 'Cancellation quantity')
    order = order_item.order

    ActiveRecord::Base.transaction do
      order.lock!
      assert_order_mutable!(order)
      order_item.lock!
      raise ServiceError, 'Quantity to cancel exceeds item quantity' if parsed_qty > order_item.quantity

      OrderItemCancellation.create!(
        tenant_id: order.tenant_id,
        order_item_id: order_item.id,
        quantity: parsed_qty,
        reason: reason,
        cancelled_by: user_name
      )

      if order_item.kot_id.present?
        kot = Kot.create!(
          tenant_id: order.tenant_id,
          order_id: order.id,
          status: :pending,
          print_count: 0
        )

        KotItem.create!(
          tenant_id: order.tenant_id,
          kot_id: kot.id,
          product_id: order_item.product_id,
          quantity: -parsed_qty,
          notes: "CANCELLED (Reason: #{reason})"
        )
      end

      order_item.bypass_kot_immutability = true
      order_item.update!(quantity: order_item.quantity - parsed_qty)

      order.order_items.reload
      order.clamp_discount_to_subtotal!
      order.recalculate_totals!
    end
  end

  def self.cancel_order!(order, reason, user_name)
    ActiveRecord::Base.transaction do
      order.lock!
      assert_order_mutable!(order)

      order.order_items.each do |item|
        next if item.quantity <= 0 || item.kot_id.blank?

        kot = Kot.create!(
          tenant_id: order.tenant_id,
          order_id: order.id,
          status: :pending,
          print_count: 0
        )

        KotItem.create!(
          tenant_id: order.tenant_id,
          kot_id: kot.id,
          product_id: item.product_id,
          quantity: -item.quantity,
          notes: "ORDER CANCELLED (Reason: #{reason})"
        )
      end

      order.status = :cancelled
      order.cancelled_by = user_name
      order.cancelled_at = Time.current
      order.cancel_reason = reason
      order.clamp_discount_to_subtotal!
      order.recalculate_totals!

      order.dining_table&.update!(status: :free, current_order_id: nil)
    end
  end

  def self.transfer_table!(source_table, target_table)
    raise ServiceError, 'Source table has no active order' if source_table.current_order_id.blank?
    raise ServiceError, 'Target table is not free' unless target_table.free?

    ActiveRecord::Base.transaction do
      source_table.lock!
      target_table.lock!

      order = source_table.current_order
      order.lock!
      assert_order_mutable!(order)

      order.update!(dining_table_id: target_table.id)
      target_table.update!(status: :occupied, current_order_id: order.id)
      source_table.update!(status: :free, current_order_id: nil)
    end
  end

  # Merges source_table's active/draft order into target_table's order:
  # - Rejects finalized orders or mismatched gst_applicable snapshots.
  # - Sums fixed monetary discounts and service charges, clamping combined discount
  #   to the combined eligible subtotal.
  # - Preserves item snapshots, notes, and KOT associations atomically.
  def self.merge_tables!(source_table, target_table)
    raise ServiceError, 'Source table has no active order' if source_table.current_order_id.blank?
    if target_table.current_order_id.blank?
      raise ServiceError, 'Target table is free (cannot merge into a free table, use transfer instead)'
    end
    raise ServiceError, 'Target table must not be merged' if target_table.merged_into_id.present?
    raise ServiceError, 'Cannot merge a table into itself' if source_table.id == target_table.id

    ActiveRecord::Base.transaction do
      source_table.lock!
      target_table.lock!

      source_order = source_table.current_order
      target_order = target_table.current_order
      source_order.lock!
      target_order.lock!

      assert_order_mutable!(source_order)
      assert_order_mutable!(target_order)

      if source_order.gst_applicable != target_order.gst_applicable
        raise ServiceError, 'Cannot merge orders with different GST applicability settings'
      end

      combined_discount = Order.quantize_money(
        BigDecimal((target_order.discount || 0).to_s) + BigDecimal((source_order.discount || 0).to_s)
      )
      combined_service = Order.quantize_money(
        BigDecimal((target_order.service_charge || 0).to_s) + BigDecimal((source_order.service_charge || 0).to_s)
      )
      if combined_service > Order::MAX_MONETARY_AMOUNT
        raise ServiceError,
              "Service charge exceeds maximum supported amount (#{Order::MAX_MONETARY_AMOUNT.to_s('F')})"
      end

      merge_order_items!(source_order, target_order)
      source_order.kots.each { |kot| kot.update!(order_id: target_order.id) }

      source_order.update!(
        status: :cancelled,
        cancel_reason: "Merged into Table #{target_table.name}",
        subtotal: BigDecimal('0.00'),
        discount: BigDecimal('0.00'),
        service_charge: BigDecimal('0.00'),
        tax: BigDecimal('0.00'),
        round_off: BigDecimal('0.00'),
        total: BigDecimal('0.00')
      )

      source_table.update!(
        merged_into_id: target_table.id,
        status: :free,
        current_order_id: nil
      )

      target_order.order_items.reload
      target_order.discount = combined_discount
      target_order.service_charge = combined_service
      target_order.clamp_discount_to_subtotal!
      target_order.recalculate_totals!
    end
  end

  def self.complete_payment!(order, payment_mode, discount: nil, service_charge: nil, notes: nil)
    mode = validate_payment_mode!(payment_mode)

    ActiveRecord::Base.transaction do
      order.lock!
      assert_order_mutable!(order)

      unsent_items = order.order_items.where(kot_id: nil)
      if unsent_items.any?
        assert_positive_unsent_quantities!(unsent_items)
        kot = Kot.create!(
          tenant_id: order.tenant_id,
          order_id: order.id,
          status: :pending,
          print_count: 0
        )

        unsent_items.each do |item|
          KotItem.create!(
            tenant_id: order.tenant_id,
            kot_id: kot.id,
            product_id: item.product_id,
            quantity: item.quantity,
            notes: item.notes
          )
          item.bypass_kot_immutability = true
          item.update!(kot_id: kot.id)
        end
      end

      order.discount = Order.parse_monetary_amount!(discount, 'Discount') unless discount.nil?
      order.service_charge = Order.parse_monetary_amount!(service_charge, 'Service charge') unless service_charge.nil?
      order.notes = notes unless notes.nil?
      order.status = :completed
      order.payment_mode = mode
      order.paid_at = Time.current
      order.order_items.reload
      order.recalculate_totals!

      order.dining_table&.update!(status: :free, current_order_id: nil)

      if order.customer
        points = (order.total / BigDecimal('100')).floor
        order.customer.increment!(:loyalty_points, points) if points.positive?
      end
    end

    order
  end

  def self.assert_order_mutable!(order)
    raise ServiceError, 'Order is already completed' if order.completed?
    raise ServiceError, 'Order is cancelled' if order.cancelled?
  end
  private_class_method :assert_order_mutable!

  def self.validate_payment_mode!(payment_mode)
    normalized = payment_mode.to_s.strip.downcase
    unless Order::ALLOWED_PAYMENT_MODES.include?(normalized)
      raise ServiceError,
            "Invalid payment mode. Allowed values: #{Order::ALLOWED_PAYMENT_MODES.join(', ')}"
    end

    normalized.to_sym
  end
  private_class_method :validate_payment_mode!

  def self.merge_order_items!(source_order, target_order)
    source_order.order_items.each do |item|
      item.bypass_kot_immutability = true
      if item.kot_id.nil?
        item_notes = normalize_notes(item.notes)
        target_item = target_order.order_items.where(
          product_id: item.product_id,
          kot_id: nil,
          price: item.price,
          gst_rate: item.gst_rate
        ).find { |candidate| normalize_notes(candidate.notes) == item_notes }

        if target_item
          new_quantity = target_item.quantity + item.quantity
          raise ServiceError, "Quantity must not exceed #{MAX_POSTGRES_INT}" if new_quantity > MAX_POSTGRES_INT

          target_item.bypass_kot_immutability = true
          target_item.update!(quantity: new_quantity)
          item.destroy!
          next
        end
      end

      item.update!(order_id: target_order.id)
    end
  end
  private_class_method :merge_order_items!

  def self.assert_positive_unsent_quantities!(unsent_items)
    invalid_item = unsent_items.find { |item| item.quantity <= 0 }
    return unless invalid_item

    raise ServiceError, "Cannot send item '#{invalid_item.name}' with zero or negative quantity to kitchen"
  end
  private_class_method :assert_positive_unsent_quantities!
end
