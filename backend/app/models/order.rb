# frozen_string_literal: true

class Order < ApplicationRecord
  MAX_MONETARY_AMOUNT = BigDecimal('99999999.99')
  ALLOWED_PAYMENT_MODES = %w[cash upi card mixed nc].freeze
  FINALIZED_STATUSES = %w[completed cancelled].freeze
  NUMERIC_PATTERN = /\A-?\d+(?:\.\d+)?\z/

  belongs_to :tenant
  acts_as_tenant :tenant

  belongs_to :user
  belongs_to :dining_table, optional: true
  belongs_to :customer, optional: true
  has_many :order_items, dependent: :destroy
  has_many :kots, dependent: :destroy

  enum :status, { draft: 0, active: 1, completed: 3, cancelled: 4 }, default: :draft
  enum :payment_mode, { cash: 0, upi: 1, card: 2, mixed: 3, nc: 4, none: 5 }, prefix: true, default: :none
  enum :order_type, { dine_in: 0, parcel: 1 }, default: :dine_in

  validates :tenant_id, :user_id, :status, :order_type, presence: true
  validates :total, :subtotal, :service_charge,
            numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: MAX_MONETARY_AMOUNT }
  validates :discount, :tax,
            numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: MAX_MONETARY_AMOUNT },
            allow_nil: true
  validates :round_off, numericality: { greater_than_or_equal_to: -1, less_than_or_equal_to: 1 }
  validates :gst_applicable, inclusion: { in: [true, false] }

  validates :dining_table_id, presence: true, if: :dine_in?
  validates :dining_table_id, absence: true, if: :parcel?
  validate :cannot_modify_finalized_order, on: :update
  validate :discount_cannot_exceed_subtotal

  after_initialize :set_defaults, if: :new_record?
  before_validation :assign_create_snapshots, on: :create

  def gst_applicable=(value)
    @gst_applicable_explicitly_set = true
    super
  end

  def self.quantize_money(value)
    BigDecimal(value.to_s).round(2, :half_up)
  end

  def self.format_money(value)
    format('%.2f', quantize_money(value || 0))
  end

  def self.parse_monetary_amount!(raw_value, field_name)
    parsed = case raw_value
             when BigDecimal
               raw_value
             when Integer
               BigDecimal(raw_value)
             when Float
               raise OrderService::ServiceError, "#{field_name} must be a finite number" unless raw_value.finite?

               BigDecimal(raw_value.to_s)
             when String
               stripped = raw_value.strip
               unless stripped.match?(NUMERIC_PATTERN)
                 raise OrderService::ServiceError, "#{field_name} must be a valid number"
               end

               BigDecimal(stripped)
             else
               raise OrderService::ServiceError, "#{field_name} must be a valid number"
             end

    unless parsed.finite?
      raise OrderService::ServiceError, "#{field_name} must be a finite number"
    end
    raise OrderService::ServiceError, "#{field_name} cannot be negative" if parsed.negative?
    raise OrderService::ServiceError, "#{field_name} exceeds maximum supported amount (#{MAX_MONETARY_AMOUNT.to_s('F')})" if parsed > MAX_MONETARY_AMOUNT

    quantize_money(parsed)
  end

  def set_defaults
    self.total ||= BigDecimal('0.00')
    self.subtotal ||= BigDecimal('0.00')
    self.tax ||= BigDecimal('0.00')
    self.discount ||= BigDecimal('0.00')
    self.service_charge ||= BigDecimal('0.00')
    self.round_off ||= BigDecimal('0.00')
  end

  def finalized?
    completed? || cancelled?
  end

  def finalized_in_database?
    persisted? && FINALIZED_STATUSES.include?(status_in_database)
  end

  def clamp_discount_to_subtotal!
    items_subtotal = compute_items_subtotal
    current_discount = self.class.quantize_money(discount || 0)
    self.discount = [current_discount, items_subtotal].min
  end

  # Desktop-compatible proportional blended GST calculation using fixed monetary
  # discount and service_charge amounts. Quantizes all persisted components to 2
  # decimal places so: subtotal - discount + service_charge + tax + round_off == total.
  def recalculate_totals!
    if finalized_in_database?
      raise OrderService::ServiceError, 'Finalized orders cannot be modified or recalculated'
    end

    items = order_items.to_a
    computed_subtotal = compute_items_subtotal(items)
    item_tax_total = items.sum(BigDecimal('0')) do |oi|
      BigDecimal(oi.price.to_s) * oi.quantity * (BigDecimal((oi.gst_rate || 0).to_s) / 100)
    end

    discount_amount = self.class.quantize_money(discount || 0)
    service_amount = self.class.quantize_money(service_charge || 0)

    assert_within_monetary_limit!(computed_subtotal, 'Subtotal')
    assert_within_monetary_limit!(discount_amount, 'Discount')
    assert_within_monetary_limit!(service_amount, 'Service charge')

    if discount_amount > computed_subtotal
      raise OrderService::ServiceError, 'Discount cannot exceed the eligible subtotal'
    end

    taxable_subtotal = [computed_subtotal - discount_amount + service_amount, BigDecimal('0')].max
    computed_tax = if gst_applicable && computed_subtotal.positive?
                     self.class.quantize_money(taxable_subtotal * (item_tax_total / computed_subtotal))
                   else
                     BigDecimal('0.00')
                   end

    assert_within_monetary_limit!(computed_tax, 'Tax')

    raw_total = taxable_subtotal + computed_tax
    rounded_total = raw_total.round(0, :half_up)
    assert_within_monetary_limit!(rounded_total, 'Total')

    self.subtotal = computed_subtotal
    self.discount = discount_amount
    self.service_charge = service_amount
    self.tax = computed_tax
    self.round_off = self.class.quantize_money(rounded_total - raw_total)
    self.total = self.class.quantize_money(rounded_total)
    save!
  end

  def financial_payload
    {
      'subtotal' => self.class.format_money(subtotal),
      'discount' => self.class.format_money(discount),
      'service_charge' => self.class.format_money(service_charge),
      'tax' => self.class.format_money(tax),
      'round_off' => self.class.format_money(round_off),
      'total' => self.class.format_money(total),
      'gst_applicable' => gst_applicable,
      'order_date' => order_date&.iso8601,
      'paid_at' => paid_at&.iso8601
    }
  end

  def as_json(options = nil)
    super(options).merge(financial_payload)
  end

  private

  def compute_items_subtotal(items = order_items.to_a)
    self.class.quantize_money(
      items.sum(BigDecimal('0')) { |oi| BigDecimal(oi.price.to_s) * oi.quantity }
    )
  end

  def assert_within_monetary_limit!(value, field_name)
    return if value.finite? && !value.negative? && value <= MAX_MONETARY_AMOUNT

    raise OrderService::ServiceError,
          "#{field_name} exceeds maximum supported amount (#{MAX_MONETARY_AMOUNT.to_s('F')})"
  end

  def assign_create_snapshots
    self.order_date ||= Time.zone.today
    return if @gst_applicable_explicitly_set

    self.gst_applicable = tenant&.restaurant_info ? tenant.restaurant_info.gst_applicable : true
  end

  def cannot_modify_finalized_order
    return unless finalized_in_database?

    errors.add(:base, 'Finalized orders cannot be modified')
  end

  def discount_cannot_exceed_subtotal
    return if finalized_in_database? || discount.nil? || subtotal.nil?

    discount_amount = self.class.quantize_money(discount)
    subtotal_amount = self.class.quantize_money(subtotal)
    return unless discount_amount > subtotal_amount

    errors.add(:discount, 'cannot exceed the eligible subtotal')
  end
end
