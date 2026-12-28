# frozen_string_literal: true

require 'rufus-scheduler'

def schedule_task(scheduler, interval, &block)
  # Introduce a special time jitter for better load distribution; never longer than one interval (a 1-minute job such as
  # EditingFlagCleanupJob used to wait up to 59 minutes after every worker restart)
  seconds = Rufus::Scheduler.parse_duration(interval)
  schedule_jitter = seconds >= 12.hours ? "#{rand(3)}h#{rand(60)}m" : "#{rand([seconds, 1.hour].min.to_i)}s"
  scheduler.in schedule_jitter do
    scheduler.every interval do
      ActiveRecord::Base.connection_pool.with_connection(&block)
    end
  end
end

if ENV['SCINOTE_SCHEDULER_ENABLED'] == 'true'
  scheduler = Rufus::Scheduler.singleton

  if ENV['ENABLE_TEMPLATES_SYNC'] == 'true'
    schedule_task(scheduler, '12h') do
      Rails.logger.info('Templates, syncing all template projects')
      updated, total = TemplatesService.new.update_all_templates
      Rails.logger.info(
        "Templates, total number of updated projects: #{updated} out of #{total}}"
      )
    end
  end

  if ENV['ENABLE_FLUICS_SYNC'] == 'true'
    schedule_task(scheduler, '24h') do
      LabelPrinters::Fluics::SyncService.new.sync_templates! if LabelPrinter.fluics.any?
    end
  end

  reminder_job_interval = ENV['REMINDER_JOB_INTERVAL'] || '1h'
  schedule_task(scheduler, reminder_job_interval) do
    # each on its own: one failing reminder job must not silently skip the ones after it on every run
    [ProjectDueDateReminderJob, ExperimentDueDateReminderJob, MyModules::DueDateReminderJob, RepositoryItemDateReminderJob,
     CalendarEventReminderJob].each do |job|
      job.perform_now
    rescue StandardError => e
      Rails.logger.error("Scheduled #{job.name} failed: #{e.class}: #{e.message}")
    end
  end

  if ENV['WOPI_ENABLED'] == 'true'
    # Clean up expired WOPI tokens
    schedule_task(scheduler, '1d') do
      Token.where(ttl: ...Time.now.utc.to_i).delete_all
    end
  end

  schedule_task(scheduler, '1d') do
    NotificationCleanupJob.perform_now
  end

  schedule_task(scheduler, '1m') do
    EditingFlagCleanupJob.perform_now
  end
end
