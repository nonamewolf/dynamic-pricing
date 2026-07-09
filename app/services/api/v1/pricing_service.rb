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
        Rails.logger.error("event=pricing_lookup outcome=miss combination=#{combination}")
        return
      end

      Rails.logger.info("event=pricing_lookup outcome=hit combination=#{combination}")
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
