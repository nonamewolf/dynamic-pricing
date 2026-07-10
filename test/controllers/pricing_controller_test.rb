require "test_helper"

class Api::V1::PricingControllerTest < ActionDispatch::IntegrationTest
  setup do
    Rails.cache.clear
  end

  test "should get pricing when rate is cached" do
    cache_key = RateCatalog.cache_key(period: "Summer", hotel: "FloatingPointResort", room: "SingletonRoom")
    Rails.cache.write(cache_key, { rate: "15000", fetched_at: Time.current.iso8601 }, expires_in: 5.minutes)

    get api_v1_pricing_url, params: {
      period: "Summer",
      hotel: "FloatingPointResort",
      room: "SingletonRoom"
    }

    assert_response :success
    assert_equal "application/json", @response.media_type

    json_response = JSON.parse(@response.body)
    assert_equal "15000", json_response["rate"]
  end

  test "should never contact rate-api from the request path" do
    cache_key = RateCatalog.cache_key(period: "Summer", hotel: "FloatingPointResort", room: "SingletonRoom")
    Rails.cache.write(cache_key, { rate: "15000", fetched_at: Time.current.iso8601 }, expires_in: 5.minutes)

    never_called = ->(*, **) { flunk "rate-api must not be called from the request path" }
    RateApiClient.stub(:get_rates, never_called) do
      RateApiClient.stub(:get_rate, never_called) do
        get api_v1_pricing_url, params: {
          period: "Summer",
          hotel: "FloatingPointResort",
          room: "SingletonRoom"
        }
      end
    end

    assert_response :success
  end

  test "should serve integer rates exactly as the rate api returned them" do
    cache_key = RateCatalog.cache_key(period: "Summer", hotel: "FloatingPointResort", room: "SingletonRoom")
    Rails.cache.write(cache_key, { rate: 13400, fetched_at: Time.current.iso8601 }, expires_in: 5.minutes)

    get api_v1_pricing_url, params: {
      period: "Summer",
      hotel: "FloatingPointResort",
      room: "SingletonRoom"
    }

    assert_response :success
    json_response = JSON.parse(@response.body)
    assert_equal 13400, json_response["rate"]
  end

  test "should return error when rate is not cached" do
    get api_v1_pricing_url, params: {
      period: "Summer",
      hotel: "FloatingPointResort",
      room: "SingletonRoom"
    }

    assert_response :internal_server_error
    assert_equal "application/json", @response.media_type

    json_response = JSON.parse(@response.body)
    assert_includes json_response["error"], "Pricing for Summer/FloatingPointResort/SingletonRoom is temporarily unavailable"
  end

  test "should return error when cached rate has expired" do
    cache_key = RateCatalog.cache_key(period: "Summer", hotel: "FloatingPointResort", room: "SingletonRoom")
    Rails.cache.write(cache_key, { rate: "15000", fetched_at: Time.current.iso8601 }, expires_in: 5.minutes)

    travel 6.minutes do
      get api_v1_pricing_url, params: {
        period: "Summer",
        hotel: "FloatingPointResort",
        room: "SingletonRoom"
      }

      assert_response :internal_server_error
      assert_equal "application/json", @response.media_type

      json_response = JSON.parse(@response.body)
      assert_includes json_response["error"], "temporarily unavailable"
    end
  end

  test "should return error without any parameters" do
    get api_v1_pricing_url

    assert_response :bad_request
    assert_equal "application/json", @response.media_type

    json_response = JSON.parse(@response.body)
    assert_includes json_response["error"], "Missing required parameters"
  end

  test "should handle empty parameters" do
    get api_v1_pricing_url, params: {
      period: "",
      hotel: "",
      room: ""
    }

    assert_response :bad_request
    assert_equal "application/json", @response.media_type

    json_response = JSON.parse(@response.body)
    assert_includes json_response["error"], "Missing required parameters"
  end

  test "should reject invalid period" do
    get api_v1_pricing_url, params: {
      period: "summer-2024",
      hotel: "FloatingPointResort",
      room: "SingletonRoom"
    }

    assert_response :bad_request
    assert_equal "application/json", @response.media_type

    json_response = JSON.parse(@response.body)
    assert_includes json_response["error"], "Invalid period"
  end

  test "should reject invalid hotel" do
    get api_v1_pricing_url, params: {
      period: "Summer",
      hotel: "InvalidHotel",
      room: "SingletonRoom"
    }

    assert_response :bad_request
    assert_equal "application/json", @response.media_type

    json_response = JSON.parse(@response.body)
    assert_includes json_response["error"], "Invalid hotel"
  end

  test "should reject invalid room" do
    get api_v1_pricing_url, params: {
      period: "Summer",
      hotel: "FloatingPointResort",
      room: "InvalidRoom"
    }

    assert_response :bad_request
    assert_equal "application/json", @response.media_type

    json_response = JSON.parse(@response.body)
    assert_includes json_response["error"], "Invalid room"
  end
end
