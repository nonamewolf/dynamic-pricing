namespace :rates do
  desc "Run a single rates refresh cycle"
  task refresh: :environment do
    RatesRefreshService.new.run
  end

  desc "Run rates refresh cycles in an endless loop"
  task refresh_loop: :environment do
    interval = Integer(ENV.fetch("RATES_REFRESH_INTERVAL_SECONDS", "270"))
    reader, writer = IO.pipe

    # This is required for a graceful shutdown
    Signal.trap("TERM") { writer.write_nonblock("x") }
    Signal.trap("INT") { writer.write_nonblock("x") }
    Rails.logger.info("event=rates_refresh_loop state=started interval_s=#{interval}")

    loop do
      begin
        Rake::Task["rates:refresh"].execute
      rescue StandardError => e
        Rails.logger.error(%(event=rates_refresh_loop outcome=cycle_crash error=#{e.class} message="#{e.message}"))
      end
      break if reader.wait_readable(interval)
    end

    Rails.logger.info("event=rates_refresh_loop state=stopped")
  end
end
