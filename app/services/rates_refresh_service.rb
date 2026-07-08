class RatesRefreshService < BaseService
  RATE_TTL = 5.minutes
  MAX_ATTEMPTS = 6
  RETRYABLE_HTTP_CODES = [500].freeze
  VALID_RATE_FORMAT = /\A\d+(\.\d+)?\z/ # non-negative integers and decimals e.g. "51300", 13400, "12.50"

  cattr_accessor :consecutive_failed_cycles, default: 0

  def run
    entries = fetch_with_retries

    if entries.blank?
      self.consecutive_failed_cycles += 1
      Rails.logger.error("RatesRefreshService: #{errors.last} (consecutive failed cycles: #{consecutive_failed_cycles})")
      return
    end

    self.consecutive_failed_cycles = 0
    Rails.cache.write_multi(entries, expires_in: RATE_TTL)
    @result = entries.size
    Rails.logger.info("RatesRefreshService: refreshed #{entries.size} of #{RateCatalog.combinations.size} rates")
  end

  private

  def fetch_with_retries
    1.upto(max_attempts) do |attempt|
      begin
        response = RateApiClient.get_rates(attributes: RateCatalog.combinations)

        if response.success?
          entries = build_entries(response.body)
          return entries if entries.any?

          failure = "HTTP 200 with no usable rates"
        elsif RETRYABLE_HTTP_CODES.include?(response.code)
          failure = "HTTP #{response.code}"
        else
          errors << "rate-api responded with unretryable HTTP #{response.code}"
          return nil
        end
      rescue Net::ReadTimeout
        failure = "read timeout"
      end

      if attempt < max_attempts
        Rails.logger.warn("RatesRefreshService: attempt #{attempt} of #{max_attempts} failed (#{failure}), retrying in #{attempt}s")
        sleep(attempt)
      else
        errors << "rate-api still failing after #{max_attempts} #{'attempt'.pluralize(max_attempts)}, last failure: #{failure}"
      end
    end

    nil
  end

  def max_attempts
    @max_attempts ||= consecutive_failed_cycles >= 2 ? 1 : MAX_ATTEMPTS
  end

  def build_entries(body)
    fetched_at = Time.current.iso8601
    JSON.parse(body).fetch("rates", []).each_with_object({}) do |entry, acc|
      period, hotel, room, rate = entry.values_at("period", "hotel", "room", "rate")
      next unless RateCatalog.known?(period: period, hotel: hotel, room: room)
      next unless rate.to_s.match?(VALID_RATE_FORMAT)

      acc[RateCatalog.cache_key(period: period, hotel: hotel, room: room)] = { rate: rate, fetched_at: fetched_at }
    end
  rescue JSON::ParserError
    {}
  end
end
