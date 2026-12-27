# frozen_string_literal: true

class Api::V1::OrderItemsController < ApplicationController
  def index
    if params[:dining_table_id].present?
      dining_table = current_tenant.dining_tables.find(params[:dining_table_id])
      order = current_tenant.orders.find_by(dining_table_id: dining_table.id, status: %i[draft active])
    elsif params[:order_id].present?
      order = current_tenant.orders.find(params[:order_id])
    end

    if order
      authorize! :read, order
      render json: {
        order_id: order.id,
        order_items: order.order_items.map { |oi| serialize_order_item(oi) }
      }
    else
      render json: { order_id: nil, order_items: [] }
    end
  end

  def create
    unless params[:order_item].is_a?(ActionController::Parameters)
      render json: { error: 'order_item must be a JSON object' }, status: :unprocessable_entity
      return
    end

    order_item = nil
    ActiveRecord::Base.transaction do
      order = find_or_initialize_order
      raise ActiveRecord::RecordNotFound, 'Active Order not found' unless order

      authorize! :update, order

      product = current_tenant.products.find(create_params.dig(:order_item, :product_id))
      quantity = OrderService.parse_positive_integer!(create_params.dig(:order_item, :quantity), 'Quantity')

      order_item = OrderService.add_item_to_order!(order, product, quantity, create_params.dig(:order_item, :notes))
    end

    render json: serialize_order_item(order_item), status: :created
  rescue ActiveRecord::RecordNotFound => e
    render json: { error: e.message }, status: :not_found
  rescue OrderService::ServiceError => e
    render json: { error: e.message }, status: :unprocessable_entity
  rescue ActiveRecord::RecordInvalid => e
    render json: { error: e.record.errors.full_messages.join(', ') }, status: :unprocessable_entity
  end

  def update
    order_item = current_tenant_order_item
    authorize! :update, order_item.order

    if order_item.kot_id.present?
      render json: { error: 'Sent items are immutable. Use cancellation endpoint instead.' },
             status: :unprocessable_entity
      return
    end

    new_qty = OrderService.parse_positive_integer!(update_params[:quantity], 'Quantity')
    ActiveRecord::Base.transaction do
      order_item.update!(quantity: new_qty)
      order_item.order.recalculate_totals!
    end

    render json: serialize_order_item(order_item).merge(total_price: Order.format_money(order_item.order.total)),
           status: :ok
  rescue ActiveRecord::RecordNotFound => e
    render json: { error: e.message }, status: :not_found
  rescue OrderService::ServiceError => e
    render json: { error: e.message }, status: :unprocessable_entity
  rescue ActiveRecord::RecordInvalid => e
    render json: { error: e.record.errors.full_messages.join(', ') }, status: :unprocessable_entity
  end

  def destroy
    order_item = current_tenant_order_item
    authorize! :update, order_item.order

    if order_item.order.finalized?
      render json: { error: 'Finalized orders cannot be modified.' }, status: :unprocessable_entity
      return
    end

    if order_item.kot_id.present?
      render json: { error: 'Sent items cannot be deleted. Use cancellation endpoint instead.' },
             status: :unprocessable_entity
      return
    end

    order = order_item.order
    ActiveRecord::Base.transaction do
      order.lock!
      raise OrderService::ServiceError, 'Finalized orders cannot be modified.' if order.finalized?

      order_item.destroy!
      order.order_items.reload
      order.clamp_discount_to_subtotal!
      order.recalculate_totals!
    end

    render json: { id: params[:id], order_id: order.id, total_price: Order.format_money(order.total) }, status: :ok
  rescue ActiveRecord::RecordNotFound => e
    render json: { error: e.message }, status: :not_found
  rescue OrderService::ServiceError => e
    render json: { error: e.message }, status: :unprocessable_entity
  rescue ActiveRecord::RecordInvalid => e
    render json: { error: e.record.errors.full_messages.join(', ') }, status: :unprocessable_entity
  end

  def cancel
    order_item = current_tenant_order_item
    authorize! :cancel, order_item.order

    quantity = OrderService.parse_positive_integer!(params[:quantity], 'Cancellation quantity')
    reason = params[:reason] || 'User requested cancel'

    OrderService.cancel_item!(order_item, quantity, reason, current_user.email)

    render json: {
      success: true,
      order_item: serialize_order_item(order_item),
      total_price: Order.format_money(order_item.order.total)
    }
  rescue ActiveRecord::RecordNotFound => e
    render json: { error: e.message }, status: :not_found
  rescue OrderService::ServiceError => e
    render json: { error: e.message }, status: :unprocessable_entity
  rescue ActiveRecord::RecordInvalid => e
    render json: { error: e.record.errors.full_messages.join(', ') }, status: :unprocessable_entity
  end

  private

  def find_or_initialize_order
    if create_params[:dining_table_id].present?
      dining_table = current_tenant.dining_tables.find(create_params[:dining_table_id])
      order = current_tenant.orders.find_by(dining_table_id: dining_table.id, status: %i[draft active])
      order ||= current_tenant.orders.create!(
        dining_table_id: dining_table.id,
        user: current_user,
        status: :draft,
        order_type: :dine_in,
        total: 0.0
      )
      if dining_table.current_order_id.blank?
        dining_table.update!(status: :occupied, current_order_id: order.id)
      end
      order
    elsif create_params[:order_id].present?
      current_tenant.orders.find(create_params[:order_id])
    end
  end

  def current_tenant
    Current.tenant
  end

  def current_tenant_order_item
    OrderItem.joins(:order).where(orders: { tenant_id: current_tenant.id }).find(params[:id])
  end

  def serialize_order_item(order_item)
    {
      id: order_item.id,
      order_id: order_item.order_id,
      product_id: order_item.product_id,
      name: order_item.name || order_item.product.name,
      quantity: order_item.quantity,
      price: order_item.price,
      gst_rate: order_item.gst_rate,
      notes: order_item.notes,
      kot_id: order_item.kot_id
    }
  end

  def create_params
    params.permit(:dining_table_id, :order_id, order_item: %i[product_id quantity notes])
  end

  def update_params
    params.permit(:quantity)
  end
end
