# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require 'json'
require 'net/http'

module OpenbenchTaskLayout
  # Files a bug report's title and text (never media) as a GitHub issue. api.github.com only, no redirects, short timeouts.
  # OBT_BUG_REPORT_TOKEN: fine-grained token for that one repository (Issues: write); without it nothing is ever posted.
  module BugReportGithub
    REPO = 'VazquezLab/scinote-web'
    ENDPOINT = URI('https://api.github.com').freeze

    class Failed < StandardError; end

    class << self
      def endpoint = ENDPOINT
      def enabled? = token.present?
      def token = ENV['OBT_BUG_REPORT_TOKEN'].to_s.strip

      def repo
        name = ENV['OBT_BUG_REPORT_REPO'].presence || REPO
        name.match?(%r{\A[A-Za-z0-9_-][\w.-]*/[A-Za-z0-9_-][\w.-]*\z}) ? name : raise(Failed, 'OBT_BUG_REPORT_REPO is not owner/name')
      end

      # Sends a pending or failed report once: returns its new status. adopt: first look for an issue a lost response left behind.
      # Returns nil when another request is sending it right now.
      def send_report(path, adopt: false)
        File.open(File.join(path, '.lock'), File::RDWR | File::CREAT, 0o600) do |lock|
          return nil unless lock.flock(File::LOCK_EX | File::LOCK_NB)

          status = BugReports.read_status(path)
          return status unless status && %w(pending failed).include?(status['state'])

          begin
            issue = (adopt && find(status['id'])) || create(status['title'], status['body'])
            status.update('state' => 'sent', 'issue_number' => issue['number'], 'issue_url' => issue['html_url'], 'error' => nil)
          rescue Failed => e
            status.update('state' => 'failed', 'error' => e.message)
          end
          BugReports.write_status(path, status)
          status
        end
      end

      private

      def find(id)
        list = request(Net::HTTP::Get, "/repos/#{repo}/issues?state=all&per_page=100&sort=created&direction=desc", expect: 200)
        raise Failed, 'GitHub sent an unexpected answer' unless list.is_a?(Array)

        list.find { |i| i.is_a?(Hash) && !i.key?('pull_request') && i['title'].to_s.start_with?("[#{id}]") }
      end

      def create(title, body)
        issue = request(Net::HTTP::Post, "/repos/#{repo}/issues", { title: title, body: body }, expect: 201)
        raise Failed, 'GitHub sent an unexpected answer' unless issue.is_a?(Hash) && issue['number'].is_a?(Integer)

        issue
      end

      def request(verb, path, payload = nil, expect:)
        uri = endpoint
        req = verb.new(path)
        req['Authorization'] = "Bearer #{token}"
        req['Accept'] = 'application/vnd.github+json'
        req['X-GitHub-Api-Version'] = '2022-11-28'
        req['User-Agent'] = 'scinote-bug-report'
        if payload
          req['Content-Type'] = 'application/json'
          req.body = JSON.generate(payload)
        end
        res = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https', open_timeout: 2, read_timeout: 3,
                                                  write_timeout: 3, max_retries: 0) { |http| http.request(req) }
        raise Failed, "GitHub answered HTTP #{res.code}" unless res.code.to_i == expect

        JSON.parse(res.body)
      rescue Failed
        raise
      rescue StandardError => e
        raise Failed, "Could not reach GitHub (#{e.class.name})"   # never the message: it may carry request details
      end
    end
  end
end
