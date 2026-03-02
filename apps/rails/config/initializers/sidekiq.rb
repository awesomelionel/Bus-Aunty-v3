Sidekiq.configure_server do |config|
  config.redis = { url: ENV.fetch("REDIS_URL", "redis://localhost:6379/0") }

  Sidekiq::Cron::Job.load_from_hash(
    "scheduler_job" => {
      "cron"  => "*/30 * * * * *",
      "class" => "SchedulerJob",
    }
  )
end

Sidekiq.configure_client do |config|
  config.redis = { url: ENV.fetch("REDIS_URL", "redis://localhost:6379/0") }
end
