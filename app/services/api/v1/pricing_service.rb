module Api::V1
  class PricingService < BaseService
    def initialize(period:, hotel:, room:)
      @period = period
      @hotel = hotel
      @room = room
    end

    def run
      entry = Rails.cache.read(cache_key)

      if entry.nil?
        errors << "Pricing for #{combination} is temporarily unavailable"
        Rails.logger.error("PricingService: no cached rate for #{combination}")
        return
      end

      @result = entry[:rate]
    end

    private

    def cache_key
      RateCatalog.cache_key(period: @period, hotel: @hotel, room: @room)
    end

    def combination
      [@period, @hotel, @room].join("/")
    end
  end
end
