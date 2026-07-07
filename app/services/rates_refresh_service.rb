class RatesRefreshService < BaseService
  RATE_TTL = 5.minutes

  def run
    response = RateApiClient.get_rates(attributes: RateCatalog.combinations)

    # TODO: validate response and add retry mechanism for HTTP500, HTTP200 with corrupted results

    entries = build_entries(response.body)
    return unless valid?

    Rails.cache.write_multi(entries, expires_in: RATE_TTL) if entries.any?
    @result = entries.size
    Rails.logger.info("RatesRefreshService: refreshed #{entries.size} of #{RateCatalog.combinations.size} rates")
  end

  private

  def build_entries(body)
    fetched_at = Time.current.iso8601
    JSON.parse(body).fetch("rates", []).each_with_object({}) do |entry, acc|
      period, hotel, room, rate = entry.values_at("period", "hotel", "room", "rate")
      next unless RateCatalog.known?(period: period, hotel: hotel, room: room)
      next unless rate.to_s.match?(/\A\d+(\.\d+)?\z/)

      acc[RateCatalog.cache_key(period: period, hotel: hotel, room: room)] = { rate: rate, fetched_at: fetched_at }
    end
  rescue JSON::ParserError => e
    errors << "rate-api returned invalid JSON: #{e.message}"
    Rails.logger.error("RatesRefreshService: #{errors.last}")
    {}
  end
end
