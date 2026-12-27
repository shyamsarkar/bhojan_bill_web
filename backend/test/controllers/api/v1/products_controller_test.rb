# frozen_string_literal: true

require 'test_helper'

class Api::V1::ProductsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @fixture_a = create_tenant_fixture(name: 'Prod Tenant A')
    @fixture_b = create_tenant_fixture(name: 'Prod Tenant B')
    @tenant_a = @fixture_a[:tenant]
    @cat_a = @fixture_a[:category]
    @product_a = @fixture_a[:product]
    @cat_b = @fixture_b[:category]
    @manager = create_actor(tenant: @tenant_a, role: :manager, email: 'prod_mgr@example.com')
  end

  test 'creates product with valid unit and returns json with unit' do
    post '/api/v1/products',
         params: { name: 'Masala Chai', unit: 'cup', price: 40.0, gst_rate: 5.0,
                   category_id: @cat_a.id, is_available: true, is_veg: true },
         headers: @manager[:headers],
         as: :json

    assert_response :created
    assert_includes response.media_type, 'application/json'
    assert_equal 'Masala Chai', parsed_response_body['name']
    assert_equal 'cup', parsed_response_body['unit']
  end

  test 'rejects missing, blank and whitespace-only unit' do
    [nil, '', '   '].each do |bad_unit|
      payload = { name: 'Bad Unit Item', price: 50.0, gst_rate: 5.0, category_id: @cat_a.id, is_available: true }
      payload[:unit] = bad_unit unless bad_unit.nil?

      post '/api/v1/products', params: payload, headers: @manager[:headers], as: :json
      assert_response :unprocessable_entity
      assert_match(/unit/i, response.body)
    end
  end

  test 'patch preserves unit when omitted and updates when provided' do
    patch "/api/v1/products/#{@product_a.id}",
          params: { price: 275.0 },
          headers: @manager[:headers],
          as: :json
    assert_response :ok
    assert_equal 'plate', parsed_response_body['unit']
    assert_equal BigDecimal('275.0'), BigDecimal(parsed_response_body['price'])

    patch "/api/v1/products/#{@product_a.id}",
          params: { unit: 'platter' },
          headers: @manager[:headers],
          as: :json
    assert_response :ok
    assert_equal 'platter', parsed_response_body['unit']

    patch "/api/v1/products/#{@product_a.id}",
          params: { unit: '  ' },
          headers: @manager[:headers],
          as: :json
    assert_response :unprocessable_entity
  end

  test 'rejects negative price and out-of-range gst while accepting 0, fractional and 100' do
    post '/api/v1/products',
         params: { name: 'Neg Price', unit: 'pcs', price: -1, gst_rate: 5, category_id: @cat_a.id, is_available: true },
         headers: @manager[:headers],
         as: :json
    assert_response :unprocessable_entity

    [-1, 100.01, 150].each do |bad_gst|
      post '/api/v1/products',
           params: { name: "Bad GST #{bad_gst}", unit: 'pcs', price: 10, gst_rate: bad_gst,
                     category_id: @cat_a.id, is_available: true },
           headers: @manager[:headers],
           as: :json
      assert_response :unprocessable_entity
    end

    [0, 7.5, 100].each do |valid_gst|
      post '/api/v1/products',
           params: { name: "OK GST #{valid_gst}", unit: 'pcs', price: 10, gst_rate: valid_gst,
                     category_id: @cat_a.id, is_available: true },
           headers: @manager[:headers],
           as: :json
      assert_response :created
      assert_equal BigDecimal(valid_gst.to_s), BigDecimal(parsed_response_body['gst_rate'])
    end
  end

  test 'rejects cross-tenant category assignment' do
    post '/api/v1/products',
         params: { name: 'CrossCat', unit: 'plate', price: 100, gst_rate: 5,
                   category_id: @cat_b.id, is_available: true },
         headers: @manager[:headers],
         as: :json
    assert_response :not_found
  end
end
