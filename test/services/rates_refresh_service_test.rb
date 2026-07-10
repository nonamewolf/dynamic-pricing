require "test_helper"

class RatesRefreshServiceTest < ActiveSupport::TestCase
  FakeResponse = Struct.new(:code, :body) do
    def success?
      code == 200
    end
  end

  SUMMER_KEY = "rates:Summer:FloatingPointResort:SingletonRoom".freeze

  setup do
    Rails.cache.clear
    RatesRefreshService.consecutive_failed_cycles = 0
  end

  test "refreshes all 36 combinations from a single batched request" do
    service, calls = run_refresh([ok_response])

    assert service.valid?
    assert_equal 36, service.result
    assert_equal 1, calls.size
    assert_equal 36, calls.first.size
    assert_equal "15000", Rails.cache.read(SUMMER_KEY)[:rate]
    assert_equal 0, RatesRefreshService.consecutive_failed_cycles
  end

  test "cached rates become unavailable after 5 minutes" do
    run_refresh([ok_response])

    assert_not_nil Rails.cache.read(SUMMER_KEY)
    travel 5.minutes + 1.second do
      assert_nil Rails.cache.read(SUMMER_KEY)
    end
  end

  test "retries on HTTP 200 with all rates missing" do
    service, calls = run_refresh([ok_response(rate: nil), ok_response])

    assert service.valid?
    assert_equal 2, calls.size
  end

  test "recovers from a mixed sequence of failures within one cycle" do
    responses = [:timeout, :connection_refused, FakeResponse.new(200, "{not json"), FakeResponse.new(500, ""), ok_response]
    service, calls = run_refresh(responses)

    assert service.valid?
    assert_equal 36, service.result
    assert_equal 5, calls.size
    assert_equal 0, RatesRefreshService.consecutive_failed_cycles
  end

  test "gives up after six attempts with increasing backoff and caches nothing" do
    slept = []
    service, calls = run_refresh([FakeResponse.new(500, "")] * 6, slept: slept)

    assert_not service.valid?
    assert_match "after 6 attempts", service.errors.first
    assert_equal 6, calls.size
    assert_equal [1, 2, 3, 4, 5], slept
    assert_equal 1, RatesRefreshService.consecutive_failed_cycles
    assert_nil Rails.cache.read(SUMMER_KEY)
  end

  test "does not retry on HTTP 429" do
    slept = []
    service, calls = run_refresh([FakeResponse.new(429, "quota")], slept: slept)

    assert_not service.valid?
    assert_match "unretryable HTTP 429", service.errors.first
    assert_equal 1, calls.size
    assert_empty slept
    assert_equal 1, RatesRefreshService.consecutive_failed_cycles
  end

  test "caches a partial response without retrying and preserves previous rates" do
    missing = { period: "Winter", hotel: "GitawayHotel", room: "BooleanTwin" }
    missing_key = RateCatalog.cache_key(**missing)
    Rails.cache.write(missing_key, { rate: "9999", fetched_at: 1.minute.ago.iso8601 }, expires_in: 2.minutes)

    remaining = RateCatalog.combinations.reject { |combination| combination == missing }
    service, calls = run_refresh([ok_response(combinations: remaining)])

    assert service.valid?
    assert_equal 35, service.result
    assert_equal 1, calls.size
    assert_equal "9999", Rails.cache.read(missing_key)[:rate]
    assert_equal "15000", Rails.cache.read(SUMMER_KEY)[:rate]
  end

  test "filters out invalid rate values and unknown combinations" do
    rates = [
      { "period" => "Summer", "hotel" => "FloatingPointResort", "room" => "SingletonRoom", "rate" => "51300" },
      { "period" => "Autumn", "hotel" => "FloatingPointResort", "room" => "SingletonRoom", "rate" => 13400 },
      { "period" => "Winter", "hotel" => "FloatingPointResort", "room" => "SingletonRoom", "rate" => nil },
      { "period" => "Spring", "hotel" => "FloatingPointResort", "room" => "SingletonRoom", "rate" => "N/A" },
      { "period" => "Summer", "hotel" => "GitawayHotel", "room" => "SingletonRoom", "rate" => "-500" },
      { "period" => "Summer", "hotel" => "FloatingPointResort", "room" => "BooleanTwin", "rate" => "12abc" },
      { "period" => "Monsoon", "hotel" => "FloatingPointResort", "room" => "SingletonRoom", "rate" => "100" }
    ]
    service, = run_refresh([FakeResponse.new(200, { "rates" => rates }.to_json)])

    assert service.valid?
    assert_equal 2, service.result
    assert_equal "51300", Rails.cache.read(SUMMER_KEY)[:rate]
    assert_equal 13400, Rails.cache.read("rates:Autumn:FloatingPointResort:SingletonRoom")[:rate]
    assert_nil Rails.cache.read("rates:Winter:FloatingPointResort:SingletonRoom")
  end

  test "makes all six attempts while under the breaker threshold" do
    RatesRefreshService.consecutive_failed_cycles = 1
    service, calls = run_refresh([FakeResponse.new(500, "")] * 6)

    assert_not service.valid?
    assert_equal 6, calls.size
    assert_equal 2, RatesRefreshService.consecutive_failed_cycles
  end

  test "probes with a single attempt once two consecutive cycles have failed" do
    RatesRefreshService.consecutive_failed_cycles = 2
    service, calls = run_refresh([FakeResponse.new(500, "")])

    assert_not service.valid?
    assert_match "after 1 attempt", service.errors.first
    assert_equal 1, calls.size
    assert_equal 3, RatesRefreshService.consecutive_failed_cycles
  end

  test "closes the breaker again on a successful probe" do
    RatesRefreshService.consecutive_failed_cycles = 5
    service, calls = run_refresh([ok_response])

    assert service.valid?
    assert_equal 1, calls.size
    assert_equal 0, RatesRefreshService.consecutive_failed_cycles
  end

  private

  def ok_response(combinations: RateCatalog.combinations, rate: "15000")
    rates = combinations.map { |combination| combination.transform_keys(&:to_s).merge("rate" => rate) }
    FakeResponse.new(200, { "rates" => rates }.to_json)
  end

  def run_refresh(responses, slept: [])
    queue = responses.dup
    calls = []
    fake_client = lambda do |attributes:|
      calls << attributes
      response = queue.shift
      raise Net::ReadTimeout if response == :timeout
      raise Errno::ECONNREFUSED if response == :connection_refused
      response
    end

    service = RatesRefreshService.new
    service.define_singleton_method(:sleep) { |seconds| slept << seconds }
    RateApiClient.stub(:get_rates, fake_client) { service.run }
    [service, calls]
  end
end
