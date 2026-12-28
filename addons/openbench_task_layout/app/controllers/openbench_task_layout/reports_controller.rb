# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require 'csv'

module OpenbenchTaskLayout
  # Recall report of an item and the weekly inventory check (lib/openbench_task_layout/reports/). ?csv=1 downloads the same tables.
  class ReportsController < ::ApplicationController
    # SciNote's page around the report needs SciNote's routes (this controller's namespace is the add-on's own)
    include ::Rails.application.routes.url_helpers
    helper ::Rails.application.routes.url_helpers
    layout 'fluid'

    def recall
      item = ::RepositoryRow.find_by(id: params[:id])
      team = item && ::Repository.find_by(id: item.repository_id)&.team
      return render_404 unless team && can_read_team?(team)

      show Reports::Recall.new(item, current_user), "recall-#{item.code}"
    end

    def audit
      team = params[:team].present? ? ::Team.find_by(id: params[:team]) : current_team
      return render_404 unless team && can_read_team?(team)

      show Reports::Audit.new(team), 'inventory-check'
    end

    private

    def show(report, name)
      @report = report
      @sections = report.sections
      unless params[:csv] == '1'
        # an HTML page only: any other format (e.g. a JSON request) gets 406, not a missing-template 500
        return head :not_acceptable unless request.format.html? || request.format == Mime::ALL

        return render 'openbench_task_layout/report', formats: [:html]
      end

      csv = CSV.generate do |out|
        @sections.each do |part|
          out << [part[:title]]
          out << part[:headers]
          part[:rows].each { |row| out << row.map { |cell| csv_cell(cell) } }
          out << []
        end
      end
      send_data "\uFEFF#{csv}", filename: "#{name}-#{Minus80.today.iso8601}.csv", type: 'text/csv; charset=utf-8'
    end

    # A spreadsheet must not run a cell as a formula.
    def csv_cell(cell)
      text = helpers.obt_report_text(cell)
      text.match?(/\A[=+\-@\t\r]/) ? "'#{text}" : text
    end

    helper do
      def obt_report_text(cell)
        cell = cell[:text] if cell.is_a?(Hash)
        cell.respond_to?(:strftime) ? I18n.l(cell.in_time_zone, format: :full) : cell.to_s
      end
    end
  end
end
