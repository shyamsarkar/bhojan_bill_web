# frozen_string_literal: true

class Api::V1::RestaurantInfosController < ApplicationController
  def show
    authorize! :read, RestaurantInfo
    info = find_or_create_restaurant_info!
    render json: info
  end

  def update
    info = find_or_create_restaurant_info!
    authorize! :update, info

    if info.update(info_params)
      render json: info
    else
      render json: { errors: info.errors.full_messages }, status: :unprocessable_entity
    end
  end

  private

  def find_or_create_restaurant_info!
    current_tenant.restaurant_info || current_tenant.create_restaurant_info!(name: current_tenant.name)
  rescue ActiveRecord::RecordNotUnique
    current_tenant.reload.restaurant_info
  end

  def current_tenant
    Current.tenant
  end

  def info_params
    permitted = %i[name logo gstin address phone email receipt_footer gst_applicable]
    if params[:restaurant_info].present?
      params.require(:restaurant_info).permit(permitted)
    else
      params.permit(permitted)
    end
  end
end
