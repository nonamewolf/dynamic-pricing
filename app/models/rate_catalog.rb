class RateCatalog
  PERIODS = %w[Summer Autumn Winter Spring].freeze
  HOTELS = %w[FloatingPointResort GitawayHotel RecursionRetreat].freeze
  ROOMS = %w[SingletonRoom BooleanTwin RestfulKing].freeze

  def self.combinations
    PERIODS.product(HOTELS, ROOMS).map do |period, hotel, room|
      { period: period, hotel: hotel, room: room }
    end
  end

  def self.known?(period:, hotel:, room:)
    PERIODS.include?(period) && HOTELS.include?(hotel) && ROOMS.include?(room)
  end

  def self.cache_key(period:, hotel:, room:)
    "rates:#{period}:#{hotel}:#{room}"
  end
end
