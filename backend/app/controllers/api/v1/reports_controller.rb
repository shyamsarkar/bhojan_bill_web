# frozen_string_literal: true

class Api::V1::ReportsController < ApplicationController
  def index
    authorize! :read, :report

    start_date = parse_date_param(params[:start_date], 30.days.ago.to_date)
    end_date = parse_date_param(params[:end_date], Time.zone.today)

    if end_date < start_date
      render json: { error: 'end_date must be on or after start_date' }, status: :unprocessable_entity
      return
    end

    orders = current_tenant.orders
                           .where(status: :completed)
                           .where('COALESCE(order_date, CAST(paid_at AS date), CAST(created_at AS date)) BETWEEN ? AND ?',
                                  start_date, end_date)

    total_revenue = orders.sum(:total)
    total_orders = orders.count
    total_tax = orders.sum(:tax)
    total_discount = orders.sum(:discount)
    total_service_charge = orders.sum(:service_charge)

    payment_modes = orders.group(:payment_mode).sum(:total)
    payment_modes_breakdown = payment_modes.map do |mode_val, revenue|
      mode_key = mode_val.is_a?(Integer) ? Order.payment_modes.key(mode_val) : mode_val
      {
        mode: mode_key.to_s.upcase,
        revenue: Order.format_money(revenue)
      }
    end

    category_data = OrderItem.joins(product: :category)
                             .joins(:order)
                             .where(orders: { tenant_id: current_tenant.id, status: Order.statuses[:completed] })
                             .where('COALESCE(orders.order_date, CAST(orders.paid_at AS date), CAST(orders.created_at AS date)) BETWEEN ? AND ?',
                                    start_date, end_date)
                             .group('categories.name')
                             .sum('order_items.price * order_items.quantity')

    category_breakdown = category_data.map do |cat_name, gross_amount|
      {
        category: cat_name,
        gross_sales: Order.format_money(gross_amount)
      }
    end

    render json: {
      date_range: {
        start_date: start_date.iso8601,
        end_date: end_date.iso8601,
        basis: 'order_date'
      },
      metrics: {
        total_revenue: Order.format_money(total_revenue),
        total_orders: total_orders,
        total_tax: Order.format_money(total_tax),
        total_discount: Order.format_money(total_discount),
        total_service_charge: Order.format_money(total_service_charge)
      },
      payment_modes: payment_modes_breakdown,
      categories: category_breakdown,
      category_sales_basis: 'pre_discount_pre_tax_item_subtotal'
    }
  rescue ArgumentError
    render json: { error: 'Invalid date format; expected YYYY-MM-DD' }, status: :unprocessable_entity
  end

  private

  def parse_date_param(raw_value, default_date)
    return default_date if raw_value.blank?

    Date.iso8601(raw_value.to_s.strip)
  end

  def current_tenant
    Current.tenant
  end
end
