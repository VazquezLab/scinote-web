# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # "Report a bug" (session auth + CSRF, any signed-in user). Saving and posting: lib/openbench_task_layout/bug_reports.rb.
  class BugReportsController < ::ApplicationController
    before_action { response.headers['Cache-Control'] = 'no-store' }
    LIMITED = -> { render json: { error: 'Too many reports in a short time; try again in a few minutes' }, status: :too_many_requests }
    rate_limit to: 5, within: 10.minutes, by: -> { current_user.id }, only: :create, name: 'create', with: LIMITED
    rate_limit to: 5, within: 10.minutes, by: -> { current_user.id }, only: :retry, name: 'retry', with: LIMITED

    rescue_from BugReports::Refused, with: ->(e) { render json: { error: e.message }, status: e.status }
    rescue_from ActionController::InvalidAuthenticityToken,
                with: -> { render json: { error: 'Your session changed; reload the page' }, status: :unprocessable_entity }

    def preview
      BugReports.dir!
      id = BugReports.new_id
      issue = BugReports.issue_text(id, fields)
      render json: { id: id, title: issue[:title], body: issue[:body], posting: BugReportGithub.enabled? }
    end

    def create
      status, created = BugReports.save(
        id: params[:id], reporter: current_user, fields: fields, post: params[:post] == 'true',
        shots: params[:screenshots], recording: params[:recording],
        meta: { page_path: params[:page_path], viewport: params[:viewport], surface: params[:surface], user_agent: request.user_agent }
      )
      status = send_issue(status) if created && status['state'] == 'pending'
      render json: summary(status)
    end

    def unsent
      render json: { reports: BugReports.unsent(current_user).map { |s| summary(s) }, posting: BugReportGithub.enabled? }
    end

    def retry
      path = BugReports.report_dir(params[:id])
      status = BugReports.read_status(path)
      raise BugReports::Refused.new('Not found', :not_found) unless status && status['reporter_id'] == current_user.id
      return render(json: summary(status)) if status['state'] == 'sent'
      raise BugReports::Refused, 'This report was saved on the lab server only' if status['state'] == 'local_only'
      raise BugReports::Refused, 'Posting to GitHub is switched off on this server' unless BugReportGithub.enabled?

      sent = BugReportGithub.send_report(path, adopt: true)
      raise BugReports::Refused.new('This report is being sent right now', :conflict) unless sent

      render json: summary(sent)
    end

    private

    def fields = BugReports.fields(params[:title], params[:expected], params[:saw])

    # The files are already saved: a failure here leaves the report "pending", for Retry.
    def send_issue(status)
      BugReportGithub.send_report(BugReports.report_dir(status['id'])) || status
    rescue StandardError => e
      Rails.logger.error("Bug report #{status['id']}: #{e.class}")
      status
    end

    def summary(status) = status.slice('id', 'state', 'title', 'body', 'issue_url', 'error')
  end
end
