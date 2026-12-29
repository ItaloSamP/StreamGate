module Scheduler
  # interval in seconds. A daily task also has the UTC hour it runs at.
  Task = Struct.new(:name, :interval, :daily_hour, :run, keyword_init: true) do
    def next_run_after(now)
      return now + interval if daily_hour.nil?

      today = now.utc.change(hour: daily_hour, min: 0, sec: 0)
      today > now ? today : today + 1.day
    end
  end
end
