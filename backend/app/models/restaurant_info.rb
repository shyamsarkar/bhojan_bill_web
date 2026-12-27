# frozen_string_literal: true

class RestaurantInfo < ApplicationRecord
  belongs_to :tenant
  acts_as_tenant :tenant

  validates :name, presence: true
  validates :tenant_id, uniqueness: true
  validates :gst_applicable, inclusion: { in: [true, false] }
end
