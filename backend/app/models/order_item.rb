# frozen_string_literal: true

class OrderItem < ApplicationRecord
  belongs_to :tenant
  acts_as_tenant :tenant

  belongs_to :order
  belongs_to :product
  belongs_to :kot, optional: true
  has_many :order_item_cancellations, dependent: :destroy

  attr_accessor :bypass_kot_immutability

  validates :quantity, presence: true, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :price, presence: true, numericality: { greater_than_or_equal_to: 0 }
  validates :gst_rate, presence: true, numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: 100 }
  validate :positive_quantity_on_create, on: :create
  validate :order_must_not_be_finalized, on: :create

  before_update :ensure_order_not_finalized
  before_update :ensure_immutable_fields, unless: :bypass_kot_immutability
  before_destroy :ensure_order_not_finalized
  before_destroy :ensure_destroyable, unless: :bypass_kot_immutability

  private

  def positive_quantity_on_create
    return unless quantity.is_a?(Integer) && quantity <= 0

    errors.add(:quantity, 'must be greater than 0')
  end

  def order_must_not_be_finalized
    return unless order&.finalized_in_database?

    errors.add(:base, 'Cannot modify items on a finalized order')
  end

  def ensure_order_not_finalized
    return unless order&.finalized_in_database?

    errors.add(:base, 'Cannot modify items on a finalized order')
    throw(:abort)
  end

  def ensure_immutable_fields
    return unless kot_id_was.present?

    return unless product_id_changed? || name_changed? || quantity_changed? || price_changed? || gst_rate_changed?

    errors.add(:base, 'Sent items are immutable and cannot be updated')
    throw(:abort)
  end

  def ensure_destroyable
    return unless kot_id.present?

    errors.add(:base, 'Sent items cannot be deleted')
    throw(:abort)
  end
end
