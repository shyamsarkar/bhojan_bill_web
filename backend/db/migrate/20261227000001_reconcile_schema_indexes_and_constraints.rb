# frozen_string_literal: true

# Reconciles historical schema drift, adds missing foreign keys/indexes and check constraints,
# and enforces restaurant_infos.tenant_id uniqueness using a non-destructive, migration-named
# unique index so rollback works safely across separate processes without metadata tables.
class ReconcileSchemaIndexesAndConstraints < ActiveRecord::Migration[8.0]
  # Each entry: [table, sql_expression, pg_canonical_expression, constraint_name]
  # PostgreSQL casts numeric literals in pg_get_constraintdef (e.g. `0` -> `0::numeric`),
  # while integer columns keep bare literals.
  CHECK_CONSTRAINTS = [
    [:orders, 'total >= 0', 'total >= 0::numeric', 'chk_orders_total_non_negative'],
    [:orders, 'subtotal >= 0', 'subtotal >= 0::numeric', 'chk_orders_subtotal_non_negative'],
    [:orders, 'service_charge >= 0', 'service_charge >= 0::numeric', 'chk_orders_service_charge_non_negative'],
    [:orders, 'discount IS NULL OR discount >= 0', 'discount IS NULL OR discount >= 0::numeric',
     'chk_orders_discount_non_negative'],
    [:orders, 'tax IS NULL OR tax >= 0', 'tax IS NULL OR tax >= 0::numeric', 'chk_orders_tax_non_negative'],
    [:order_items, 'quantity >= 0', 'quantity >= 0', 'chk_order_items_quantity_non_negative'],
    [:order_items, 'price >= 0', 'price >= 0::numeric', 'chk_order_items_price_non_negative'],
    [:order_items, 'gst_rate >= 0', 'gst_rate >= 0::numeric', 'chk_order_items_gst_rate_non_negative'],
    [:order_item_cancellations, 'quantity > 0', 'quantity > 0', 'chk_order_item_cancellations_quantity_positive'],
    [:kot_items, 'quantity <> 0', 'quantity <> 0', 'chk_kot_items_quantity_non_zero'],
    [:kots, 'print_count >= 0', 'print_count >= 0', 'chk_kots_print_count_non_negative'],
    [:products, 'price >= 0', 'price >= 0::numeric', 'chk_products_price_non_negative'],
    [:products, 'gst_rate >= 0', 'gst_rate >= 0::numeric', 'chk_products_gst_rate_non_negative'],
    [:customers, 'loyalty_points >= 0', 'loyalty_points >= 0', 'chk_customers_loyalty_points_non_negative']
  ].freeze

  # Dedicated 53-byte name (under PostgreSQL's 63-byte identifier limit) so rollback can identify
  # and remove only this migration's unique index without touching pre-existing indexes.
  RESTAURANT_INFOS_TENANT_UNIQUE_INDEX = 'idx_mig_20261227000001_restaurant_infos_tenant_unique'

  def up
    # 1. Reconcile indexes present in committed schema.rb (2026_01_01_000013)
    #    but absent from historical migrations.
    ensure_index(:orders, :status, name: 'index_orders_on_status')
    ensure_index(:order_items, :kot_id, name: 'index_order_items_on_kot_id')

    # 2. Add missing FK and indexes on dining_tables.
    #    Note: current_order_id is intentionally non-unique because OrderService.transfer_table!
    #    assigns target_table.current_order_id before clearing source_table.current_order_id.
    ensure_index(:dining_tables, :merged_into_id, name: 'index_dining_tables_on_merged_into_id')
    ensure_index(:dining_tables, :current_order_id, name: 'index_dining_tables_on_current_order_id')
    ensure_foreign_key(:dining_tables, :orders, column: :current_order_id, on_delete: :nullify)

    # 3. Enforce single restaurant_info per tenant without removing any pre-existing index.
    ensure_unique_restaurant_infos_tenant_index

    # 4. Ensure deleting a rotated auth_token does not fail on self-referential lineage FK.
    ensure_foreign_key(:auth_tokens, :auth_tokens, column: :replaced_by_id, on_delete: :nullify)

    # 5. Query-backed composite indexes for hot POS, reporting, and KDS queries.
    ensure_index(:orders, %i[tenant_id status updated_at],
                 name: 'index_orders_on_tenant_id_and_status_and_updated_at')
    ensure_index(:kots, %i[tenant_id status created_at],
                 name: 'index_kots_on_tenant_id_and_status_and_created_at')

    # 6. Non-negative / non-zero database check constraints matching existing model validations.
    CHECK_CONSTRAINTS.each do |table, expression, pg_expression, name|
      ensure_check_constraint(table, expression, pg_expression: pg_expression, name: name)
    end
  end

  def down
    CHECK_CONSTRAINTS.reverse_each do |table, _expression, _pg_expression, name|
      remove_check_constraint table, name: name if check_constraint_exists?(table, name: name)
    end

    remove_index :kots, name: 'index_kots_on_tenant_id_and_status_and_created_at', if_exists: true
    remove_index :orders, name: 'index_orders_on_tenant_id_and_status_and_updated_at', if_exists: true

    ensure_foreign_key(:auth_tokens, :auth_tokens, column: :replaced_by_id, on_delete: nil)

    remove_migration_restaurant_infos_tenant_index

    remove_foreign_key_if_present(:dining_tables, :orders, column: :current_order_id)
    remove_index :dining_tables, name: 'index_dining_tables_on_current_order_id', if_exists: true
    remove_index :dining_tables, name: 'index_dining_tables_on_merged_into_id', if_exists: true

    # Intentionally preserve index_order_items_on_kot_id and index_orders_on_status on rollback.
    # Both indexes existed in the original committed schema.rb (version 2026_01_01_000013) even
    # though historical migrations omitted them. Because Active Record does not track per-object
    # migration ownership, removing them in `down` would drop pre-existing indexes on
    # schema-loaded databases.
  end

  private

  def ensure_unique_restaurant_infos_tenant_index
    assert_no_duplicate_restaurant_info_tenants!
    return if equivalent_indexes(:restaurant_infos, %i[tenant_id], unique: true).any?

    guard_index_name_available!(:restaurant_infos, RESTAURANT_INFOS_TENANT_UNIQUE_INDEX)
    add_index :restaurant_infos, :tenant_id, unique: true, name: RESTAURANT_INFOS_TENANT_UNIQUE_INDEX
  end

  def remove_migration_restaurant_infos_tenant_index
    existing = indexes(:restaurant_infos).find { |idx| idx.name == RESTAURANT_INFOS_TENANT_UNIQUE_INDEX }
    return unless existing

    unless equivalent_index?(existing, ['tenant_id'], unique: true)
      raise ActiveRecord::MigrationError,
            "Index #{RESTAURANT_INFOS_TENANT_UNIQUE_INDEX} on restaurant_infos has an unexpected " \
            "definition (columns=#{existing.columns.inspect}, unique=#{existing.unique}, " \
            "where=#{existing.where.inspect}, valid=#{existing.valid?}); refusing to drop it."
    end

    remove_index :restaurant_infos, name: RESTAURANT_INFOS_TENANT_UNIQUE_INDEX
  end

  def assert_no_duplicate_restaurant_info_tenants!
    duplicates = select_values(<<~SQL.squish)
      SELECT tenant_id
      FROM restaurant_infos
      GROUP BY tenant_id
      HAVING COUNT(*) > 1
    SQL
    return if duplicates.empty?

    raise ActiveRecord::MigrationError,
          'Cannot add unique index on restaurant_infos.tenant_id; ' \
          "duplicate tenant_id(s) found: #{duplicates.join(', ')}"
  end

  def ensure_index(table, columns, name:, unique: false)
    return if equivalent_indexes(table, columns, unique: unique).any?

    guard_index_name_available!(table, name)
    add_index table, columns, unique: unique, name: name
  end

  def equivalent_indexes(table, columns, unique: false)
    target_cols = Array(columns).map(&:to_s)
    indexes(table).select { |idx| equivalent_index?(idx, target_cols, unique: unique) }
  end

  def equivalent_index?(index, target_cols, unique:)
    matches_basic_index?(index, target_cols, unique: unique) &&
      matches_standard_btree_options?(index)
  end

  def matches_basic_index?(index, target_cols, unique:)
    index.valid? && index.columns == target_cols && index.unique == unique && index.using == :btree
  end

  def matches_standard_btree_options?(index)
    index.where.nil? && !index.nulls_not_distinct && index.orders.blank? &&
      index.opclasses.blank? && index.include.blank?
  end

  def guard_index_name_available!(table, name)
    conflict = indexes(table).find { |idx| idx.name == name }
    return unless conflict

    raise ActiveRecord::MigrationError,
          "Index name #{name} on #{table} is already used by a non-equivalent index " \
          "(columns=#{conflict.columns.inspect}, unique=#{conflict.unique}, where=#{conflict.where.inspect})"
  end

  def ensure_foreign_key(from_table, to_table, column:, on_delete:)
    matching = matching_foreign_keys(from_table, to_table, column: column)
    return if matching.one? && foreign_key_matches?(matching.first, on_delete: on_delete)

    matching.each do |fk|
      remove_foreign_key from_table, name: fk.name
    end

    options = { column: column }
    options[:on_delete] = on_delete unless on_delete.nil?
    add_foreign_key from_table, to_table, **options
  end

  def remove_foreign_key_if_present(from_table, to_table, column:)
    matching_foreign_keys(from_table, to_table, column: column).each do |fk|
      remove_foreign_key from_table, name: fk.name
    end
  end

  def matching_foreign_keys(from_table, to_table, column:)
    foreign_keys(from_table).select do |fk|
      fk.to_table == to_table.to_s && fk.column == column.to_s
    end
  end

  def foreign_key_matches?(foreign_key, on_delete:)
    foreign_key.on_delete == on_delete &&
      foreign_key.on_update.nil? &&
      foreign_key.primary_key == 'id' &&
      foreign_key.validated? &&
      !foreign_key.deferrable
  end

  def ensure_check_constraint(table, expression, pg_expression:, name:)
    existing = check_constraints(table).find { |constraint| constraint.name == name }
    return verify_check_constraint!(existing, table, expression, pg_expression) if existing

    add_check_constraint table, expression, name: name
  end

  def verify_check_constraint!(constraint, table, expression, pg_expression)
    unless constraint.validated?
      raise ActiveRecord::MigrationError,
            "Existing check constraint #{constraint.name} on #{table} is NOT VALID"
    end

    actual = normalize_constraint_expression(constraint.expression)
    expected_values = [expression, pg_expression].map { |expr| normalize_constraint_expression(expr) }
    return if expected_values.include?(actual)

    raise ActiveRecord::MigrationError,
          "Existing check constraint #{constraint.name} on #{table} has unexpected definition: " \
          "expected #{pg_expression.inspect}, got #{constraint.expression.inspect}"
  end

  def normalize_constraint_expression(expr)
    strip_outer_parens(expr.to_s.squish)
  end

  def strip_outer_parens(expr)
    result = expr
    while result.start_with?('(') && result.end_with?(')') && outer_parens_wrap_all?(result)
      result = result[1..-2].strip
    end
    result
  end

  def outer_parens_wrap_all?(expr)
    depth = 0
    expr.each_char.with_index do |ch, idx|
      depth += 1 if ch == '('
      depth -= 1 if ch == ')'
      return false if depth.zero? && idx < expr.length - 1
    end
    depth.zero?
  end
end
