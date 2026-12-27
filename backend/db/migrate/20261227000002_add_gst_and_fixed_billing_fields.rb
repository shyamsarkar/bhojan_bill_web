# frozen_string_literal: true

# Adds restaurant-level GST applicability, order-level GST snapshot, business order_date,
# and paid_at timestamp. Also performs a one-time conversion of legacy percentage-based
# orders.discount and orders.service_charge values into fixed monetary amounts using
# ROUND(subtotal * value / 100.0, 2).
class AddGstAndFixedBillingFields < ActiveRecord::Migration[8.0]
  def up
    add_column :restaurant_infos, :gst_applicable, :boolean, null: false, default: true
    add_column :orders, :gst_applicable, :boolean, null: false, default: true
    add_column :orders, :order_date, :date
    add_column :orders, :paid_at, :datetime

    add_index :orders, %i[tenant_id status paid_at],
              name: 'index_orders_on_tenant_id_and_status_and_paid_at'
    add_index :orders, %i[tenant_id status order_date],
              name: 'index_orders_on_tenant_id_and_status_and_order_date'

    # Backfill business date from creation timestamp for existing rows.
    execute(<<~SQL.squish)
      UPDATE orders
      SET order_date = CAST(created_at AS date)
      WHERE order_date IS NULL
    SQL

    # Best-available historical proxy for completed orders (status = 3) created before paid_at existed.
    execute(<<~SQL.squish)
      UPDATE orders
      SET paid_at = updated_at
      WHERE status = 3 AND paid_at IS NULL
    SQL

    # Convert pre-existing percentage-based discount and service_charge rows to fixed amounts.
    # Clamps discount to non-negative subtotal so check constraints remain satisfied.
    execute(<<~SQL.squish)
      UPDATE orders
      SET discount = CASE
            WHEN discount IS NULL THEN NULL
            ELSE LEAST(GREATEST(subtotal, 0), ROUND(subtotal * discount / 100.0, 2))
          END,
          service_charge = ROUND(subtotal * service_charge / 100.0, 2)
    SQL
  end

  def down
    # Note: legacy percentage-to-fixed-amount conversion performed in `up` is not losslessly
    # reversible (especially when subtotal = 0 or discount was clamped), so `down` removes only
    # the added columns and indexes without attempting to fabricate percentage values.
    remove_index :orders, name: 'index_orders_on_tenant_id_and_status_and_order_date', if_exists: true
    remove_index :orders, name: 'index_orders_on_tenant_id_and_status_and_paid_at', if_exists: true

    remove_column :orders, :paid_at
    remove_column :orders, :order_date
    remove_column :orders, :gst_applicable
    remove_column :restaurant_infos, :gst_applicable
  end
end
