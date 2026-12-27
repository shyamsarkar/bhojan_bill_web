# frozen_string_literal: true

class Api::V1::OrdersController < ApplicationController
  ALLOWED_INDEX_STATUSES = %w[pending draft active completed cancelled].freeze

  def index
    authorize! :read, Order
    status_filter = (params[:status].presence || 'pending').to_s.downcase
    unless ALLOWED_INDEX_STATUSES.include?(status_filter)
      render json: { error: "Invalid status filter. Allowed values: #{ALLOWED_INDEX_STATUSES.join(', ')}" },
             status: :unprocessable_entity
      return
    end

    db_status = %w[pending active].include?(status_filter) ? :active : status_filter.to_sym
    orders = current_tenant.orders
                           .where(status: db_status)
                           .includes(:dining_table, :customer)
                           .order(updated_at: :desc)
    orders = orders.where(order_type: params[:order_type]) if params[:order_type].present?

    order_list = orders.to_a
    item_counts = if order_list.any?
                    OrderItem.where(tenant_id: current_tenant.id, order_id: order_list.map(&:id))
                             .group(:order_id)
                             .sum(:quantity)
                  else
                    {}
                  end

    payload = order_list.map do |ord|
      ord.as_json(include: %i[dining_table customer]).merge('item_count' => item_counts.fetch(ord.id, 0).to_i)
    end

    render json: payload
  end

  def show
    authorize! :read, order
    render json: order_with_items_json(order)
  end

  def create
    authorize! :create, Order

    new_order = current_tenant.orders.new(create_order_params)
    new_order.user = current_user
    new_order.status = :draft
    new_order.total = BigDecimal('0.00')

    if new_order.save
      new_order.dining_table&.update!(status: :occupied, current_order_id: new_order.id)
      render json: order_with_items_json(new_order), status: :created
    else
      render json: { errors: new_order.errors.full_messages }, status: :unprocessable_entity
    end
  end

  def update
    authorize! :update, order
    permitted = update_order_params

    ActiveRecord::Base.transaction do
      order.lock!
      raise OrderService::ServiceError, 'Finalized orders cannot be modified' if order.finalized?

      attrs = permitted.to_h
      if attrs.key?('discount')
        attrs['discount'] = Order.parse_monetary_amount!(attrs['discount'], 'Discount')
      end
      if attrs.key?('service_charge')
        attrs['service_charge'] = Order.parse_monetary_amount!(attrs['service_charge'], 'Service charge')
      end

      order.assign_attributes(attrs)
      order.recalculate_totals!
    end

    render json: order_with_items_json(order)
  rescue OrderService::ServiceError => e
    render json: { error: e.message }, status: :unprocessable_entity
  rescue ActiveRecord::RecordInvalid => e
    render json: { errors: e.record.errors.full_messages }, status: :unprocessable_entity
  end

  def kot
    authorize! :update, order
    OrderService.transition_to_active!(order)
    render json: order_with_items_json(order)
  rescue OrderService::ServiceError => e
    render json: { error: e.message }, status: :unprocessable_entity
  rescue ActiveRecord::RecordInvalid => e
    render json: { error: e.record.errors.full_messages.join(', ') }, status: :unprocessable_entity
  end

  def pay
    authorize! :pay, order
    payment_kwargs = { notes: params.key?(:notes) ? params[:notes] : nil }
    payment_kwargs[:discount] = params[:discount] if params.key?(:discount)
    payment_kwargs[:service_charge] = params[:service_charge] if params.key?(:service_charge)

    OrderService.complete_payment!(order, params[:payment_mode], **payment_kwargs)
    render json: order_with_items_json(order)
  rescue OrderService::ServiceError => e
    render json: { error: e.message }, status: :unprocessable_entity
  rescue ActiveRecord::RecordInvalid => e
    render json: { error: e.record.errors.full_messages.join(', ') }, status: :unprocessable_entity
  end

  def cancel
    authorize! :cancel, order
    reason = params[:reason] || 'User requested cancel'
    OrderService.cancel_order!(order, reason, current_user.email)
    render json: order_with_items_json(order)
  rescue OrderService::ServiceError => e
    render json: { error: e.message }, status: :unprocessable_entity
  rescue ActiveRecord::RecordInvalid => e
    render json: { error: e.record.errors.full_messages.join(', ') }, status: :unprocessable_entity
  end

  private

  def order
    @order ||= current_tenant.orders.find(params[:id])
  end

  def current_tenant
    Current.tenant
  end

  def create_order_params
    permitted = %i[dining_table_id customer_id notes order_type]
    if params[:order].is_a?(ActionController::Parameters)
      params.require(:order).permit(permitted)
    else
      params.permit(permitted)
    end
  end

  def update_order_params
    permitted = %i[dining_table_id customer_id notes discount service_charge order_type]
    if params[:order].is_a?(ActionController::Parameters)
      params.require(:order).permit(permitted)
    else
      params.permit(permitted)
    end
  end

  def order_with_items_json(ord)
    ord.as_json(
      include: {
        order_items: {
          include: :product
        },
        dining_table: {},
        customer: {}
      }
    )
  end
end
