# frozen_string_literal: true

require 'test_helper'

class Api::V1::RestaurantInfosControllerTest < ActionDispatch::IntegrationTest
  setup do
    @fixture_a = create_tenant_fixture(name: 'RI Tenant A')
    @fixture_b = create_tenant_fixture(name: 'RI Tenant B')
    @owner_a = create_actor(tenant: @fixture_a[:tenant], role: :owner, email: 'ri_owner_a@example.com')
    @waiter_a = create_actor(tenant: @fixture_a[:tenant], role: :waiter, email: 'ri_waiter_a@example.com')
    @owner_b = create_actor(tenant: @fixture_b[:tenant], role: :owner, email: 'ri_owner_b@example.com')
  end

  test 'defaults gst_applicable to true and allows authorized tenant update' do
    get '/api/v1/restaurant_infos/1', headers: @owner_a[:headers]
    assert_response :ok
    assert_equal true, parsed_response_body['gst_applicable']

    patch '/api/v1/restaurant_infos/1',
          params: { gst_applicable: false, name: 'No GST Cafe' },
          headers: @owner_a[:headers],
          as: :json
    assert_response :ok
    assert_equal false, parsed_response_body['gst_applicable']
    assert_equal 'No GST Cafe', parsed_response_body['name']

    # Tenant B remains unaffected
    get '/api/v1/restaurant_infos/1', headers: @owner_b[:headers]
    assert_response :ok
    assert_equal true, parsed_response_body['gst_applicable']
  end

  test 'waiter cannot update restaurant gst setting' do
    patch '/api/v1/restaurant_infos/1',
          params: { gst_applicable: false },
          headers: @waiter_a[:headers],
          as: :json
    assert_response :forbidden
  end
end
