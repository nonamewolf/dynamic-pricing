  namespace :rates do
  desc "Run a single rates refresh cycle"
  task refresh: :environment do
    RatesRefreshService.new.run
  end

  desc "Run rates refresh cycles in an endless loop"
  task refresh_loop: :environment do
    interval = Integer(ENV.fetch("RATES_REFRESH_INTERVAL_SECONDS", "240"))
    reader, writer = IO.pipe

    # This is required for a graceful shutdown
    Signal.trap("TERM") { writer.write_nonblock("x") }
    Signal.trap("INT") { writer.write_nonblock("x") }
    Rails.logger.info("rates:refresh_loop started, interval: #{interval}s")

    loop do
      begin
        Rake::Task["rates:refresh"].execute
      rescue StandardError => e
        Rails.logger.error("rates:refresh_loop cycle failed: #{e.class}: #{e.message}")
      end
      break if reader.wait_readable(interval)
    end

    Rails.logger.info("rates:refresh_loop stopped")
  end
end
