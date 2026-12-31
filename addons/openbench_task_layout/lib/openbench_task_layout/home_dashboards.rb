# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require_relative 'item_uses'
require_relative 'monitoring'
require_relative 'minus80'
require_relative 'reports/audit'

module OpenbenchTaskLayout
  # The "Lab" and "PI" views of Home (home_controller.rb, pi_controller.rb). Read-only queries.
  # Settings: OBT_PI_USER_IDS (comma-separated user ids who get the PI view; empty = nobody; set by the server operator only),
  # OBT_LAB_MANAGER_EMAIL (only picks that person's default tab; grants nothing).
  module HomeDashboards
    DAYS_USED = 30
    DAYS_AHEAD = 30
    DAYS_BOOKED = 14
    DAYS_DUE = 14
    TOP_USED = 20
    DATES_SHOWN = 50
    LOW_SHOWN = 100

    module_function

    # Only all-digit entries count: "1 2", "1abc" or "-1" are ignored, never read as a number.
    def pi_ids = ENV['OBT_PI_USER_IDS'].to_s.split(',').map(&:strip).grep(/\A\d+\z/).map(&:to_i)

    def pi?(user) = !user.nil? && pi_ids.include?(user.id)

    def lab_manager?(user)
      email = ENV['OBT_LAB_MANAGER_EMAIL'].to_s.strip
      !email.empty? && !user.nil? && user.email.to_s.casecmp?(email)
    end

    # The inventories of `team` this person may read (their own and shared ones), not archived or discarded.
    def inventories(user, team)
      ::Repository.readable_by_user(user, team).where(archived: false, discarded_at: nil).order(:name, :id)
                  .select { |repository| ItemUses.can?(:read_repository, user, repository) }
    end

    # The person's role view, for a plain visit of Home; nil = core's Home.
    def default_path(controller)
      request = controller.request
      return unless request.get? && request.format.html? && request.query_parameters.empty?

      team = controller.send(:current_team)
      return unless team && controller.send(:can_read_team?, team)

      user = controller.send(:current_user)
      urls = ::Rails.application.routes.url_helpers
      return urls.obt_home_pi_path if pi?(user)

      urls.obt_home_lab_path if lab_manager?(user)
    end

    # Prepended on DashboardsController (engine.rb).
    module DefaultTab
      def show
        path = HomeDashboards.default_path(self)
        path ? redirect_to(path) : super
      end
    end

    # --- the lab view ------------------------------------------------------------------------------------------------------------

    class Lab
      def initialize(user, team)
        @user = user
        @team = team
      end

      def repositories = @repositories ||= HomeDashboards.inventories(@user, @team)
      def repository_ids = repositories.map(&:id)
      def names = @names ||= repositories.to_h { |r| [r.id, r.name] }
      def rows = ::RepositoryRow.where(repository_id: repository_ids, archived: false)

      def needs_action = Reports::Audit.new(@team, inventory_ids: repository_ids).needs_action

      # Items with "Monitor stock" on whose stock is at or below the threshold, or gone. [[item, amount text, threshold text]]
      def low_stock
        @low_stock ||= begin
          list = rows.where(id: Monitoring.switched_on.select(:item_id))
                     .joins(sanitize([<<~SQL.squish, ::RepositoryColumn.data_types['RepositoryStockValue']]))
                       INNER JOIN repository_cells obt_c ON obt_c.repository_row_id = repository_rows.id AND obt_c.value_type = 'RepositoryStockValue'
                       INNER JOIN repository_columns obt_col ON obt_col.id = obt_c.repository_column_id AND obt_col.data_type = ?
                       INNER JOIN repository_stock_values obt_v ON obt_v.id = obt_c.value_id AND obt_v.type IS NULL
                       LEFT JOIN repository_stock_unit_items obt_u ON obt_u.id = obt_v.repository_stock_unit_item_id
                     SQL
                     .where('obt_v.amount <= 0 OR obt_v.amount <= obt_v.low_stock_threshold')
          total = list.count
          shown = list.order(:repository_id, :name, :id).limit(LOW_SHOWN)
                      .pluck(:id, :name, :repository_id, Arel.sql('obt_v.amount'), Arel.sql('obt_u.data'), Arel.sql('obt_v.low_stock_threshold'))
                      .map do |id, name, repository_id, amount, unit, threshold|
                        { id: id, name: name, repository_id: repository_id, amount: quantity(amount, unit), threshold: (quantity(threshold, unit) if threshold) }
                      end
          [shown, total]
        end
      end

      # Stock that left in the last 30 days, per item and unit: used in tasks (an Undo writes a negative row, so it nets out) and
      # lowered by editing the stock (amount = new - old there). Units are never added together.
      def used(since: DAYS_USED.days.ago)
        return [] if repository_ids.empty?

        sql = sanitize([<<~SQL.squish, repository_ids, since, TOP_USED])
          SELECT * FROM (
            SELECT r.id AS item_id, r.name, r.repository_id, COALESCE(l.unit, '') AS unit,
                   GREATEST(SUM(l.amount) FILTER (WHERE l.reference_type = 'MyModuleRepositoryRow'), 0) AS used,
                   COALESCE(SUM(-l.amount) FILTER (WHERE l.reference_type = 'RepositoryBase' AND l.amount < 0), 0) AS lowered
            FROM repository_ledger_records l
            INNER JOIN repository_cells c ON c.value_id = l.repository_stock_value_id AND c.value_type = 'RepositoryStockValue'
            INNER JOIN repository_rows r ON r.id = c.repository_row_id AND r.archived = FALSE AND r.repository_id IN (?)
            WHERE l.created_at >= ?
            GROUP BY r.id, r.name, r.repository_id, COALESCE(l.unit, '')
          ) t WHERE used > 0 OR lowered > 0 ORDER BY used + lowered DESC, name, item_id LIMIT ?
        SQL
        ::ActiveRecord::Base.lease_connection.select_all(sql).map do |r|
          { id: r['item_id'], name: r['name'], repository_id: r['repository_id'],
            used: quantity(r['used'], r['unit']), lowered: quantity(r['lowered'], r['unit']) }
        end
      end

      # Items expiring, or due for calibration (date columns named "Expires" or with a reminder), up to 30 days from now, overdue
      # included, "Closed" items left out. Returns [first 50 by date, total].
      def due_dates
        @due_dates ||= begin
          columns = ::RepositoryColumn.where(repository_id: repository_ids, data_type: %w(RepositoryDateValue RepositoryDateTimeValue))
                                      .select { |c| c.name.to_s.squish.casecmp?('expires') || c.metadata['reminder_value'].present? }
                                      .index_by(&:id)
          list = columns.empty? ? [] : date_entries(columns)
          [list.first(DATES_SHOWN), list.size]
        end
      end

      # Equipment bookings of the next 14 days (none while Equipment Booking is off).
      def bookings
        return nil unless ::Repository.equipment_booking_enabled?

        from = Minus80.today
        to = from + DAYS_BOOKED
        zone = Minus80.zone
        items = rows.select(:id)
        events = ::CalendarEvent.equipment_booking.where(team_id: @team.id, subject_type: 'RepositoryRow', subject_id: items)
                                .where('(start_datetime <= :to_time AND end_datetime >= :from_time) OR (start_date <= :to AND end_date >= :from)',
                                       from: from, to: to, from_time: zone.local(from.year, from.month, from.day).utc,
                                       to_time: zone.local(to.year, to.month, to.day).end_of_day.utc)
                                .includes(:subject).to_a
        events.sort_by { |e| e.start_datetime || zone.local(e.start_date.year, e.start_date.month, e.start_date.day) }
      end

      private

      def date_entries(columns)
        today = Minus80.today
        last = today + DAYS_AHEAD
        zone = Minus80.zone
        day_end = zone.local(last.year, last.month, last.day).end_of_day
        cells = ::RepositoryCell.where(repository_column_id: columns.keys, value_type: 'RepositoryDateTimeValueBase',
                                       repository_row_id: rows.where.not(id: closed_ids).select(:id))
                                .joins('INNER JOIN repository_date_time_values obt_d ON obt_d.id = repository_cells.value_id')
                                .where('obt_d.data < ?', (last + 2).to_time(:utc))
                                .pluck(:repository_row_id, :repository_column_id, Arel.sql('obt_d.data'))
        entries = cells.filter_map do |row_id, column_id, data|
          column = columns[column_id]
          next unless data

          # a date without a time is stored at midnight UTC and never converted (core: skip_time_zone_conversion); a date and time
          # counts when it falls before the end of the lab's day
          if column.data_type == 'RepositoryDateValue'
            date = data.utc.to_date
            next if date > last

            { row_id: row_id, column: column.name, date: date, at: nil, overdue: date < today }
          else
            next if data > day_end

            at = data.in_time_zone(zone)
            { row_id: row_id, column: column.name, date: at.to_date, at: at, overdue: data < Time.current }
          end
        end
        items = ::RepositoryRow.where(id: entries.pluck(:row_id)).pluck(:id, :name, :repository_id).to_h { |id, *rest| [id, rest] }
        entries.map { |e| e.merge(id: e[:row_id], name: items[e[:row_id]][0], repository_id: items[e[:row_id]][1]) }
               .sort_by { |e| [e[:date], e[:name].to_s.downcase, e[:id]] }
      end

      # Items whose column "Status" (list or status type) says Closed.
      def closed_ids
        base = ::RepositoryRow.where(repository_id: repository_ids).joins(repository_cells: :repository_column).where('LOWER(TRIM(repository_columns.name)) = ?', 'status')
        list = base.joins("INNER JOIN repository_list_values v ON v.id = repository_cells.value_id AND repository_cells.value_type = 'RepositoryListValue' " \
                          'INNER JOIN repository_list_items o ON o.id = v.repository_list_item_id').where("LOWER(TRIM(o.data)) = 'closed'")
        status = base.joins("INNER JOIN repository_status_values v ON v.id = repository_cells.value_id AND repository_cells.value_type = 'RepositoryStatusValue' " \
                            'INNER JOIN repository_status_items o ON o.id = v.repository_status_item_id').where("LOWER(TRIM(o.status)) = 'closed'")
        list.pluck(:id) + status.pluck(:id)
      end

      def quantity(amount, unit) = StockGuards.quantity(amount || 0, unit)
      def sanitize(parts) = ::ActiveRecord::Base.sanitize_sql_array(parts)
    end

    # --- the PI view -------------------------------------------------------------------------------------------------------------

    class Pi
      def initialize(user, team)
        @user = user
        @team = team
      end

      def today = Minus80.today
      def soon = today + DAYS_DUE

      def projects
        @projects ||= ::Project.readable_by_user(@user, @team).where(team_id: @team.id, archived: false).where('projects.template IS NOT TRUE')
                               .includes(:supervised_by).order(:name, :id).to_a
      end

      def experiments
        @experiments ||= ::Experiment.readable_by_user(@user, @team).where(project_id: projects.map(&:id), archived: false)
                                     .includes(:project).order(:due_date, :name, :id).to_a
      end

      def open_experiments = experiments.reject(&:done_at)

      def overdue_experiments = open_experiments.select { |e| e.due_date && e.due_date.to_date < today }

      def upcoming_experiments
        open_experiments.select { |e| [e.start_date, e.due_date].compact.any? { |d| d.to_date.between?(today, soon) } }
      end

      def running_experiments = open_experiments.select(&:started_at)
      def undated_count = open_experiments.count { |e| e.start_date.nil? && e.due_date.nil? }

      # Uncompleted tasks of the open experiments.
      def tasks
        ::MyModule.readable_by_user(@user, @team).where(experiment_id: open_experiments.map(&:id), archived: false, state: 'uncompleted')
      end

      def open_tasks = @open_tasks ||= tasks.includes(experiment: :project).order(:due_date, :id).to_a
      def overdue_tasks = open_tasks.select { |t| t.due_date && t.due_date < Time.current }

      def due_soon_tasks
        limit = Minus80.zone.local(soon.year, soon.month, soon.day).end_of_day
        open_tasks.select { |t| t.due_date && t.due_date >= Time.current && t.due_date <= limit }
      end

      # One entry per project, from the lists above plus one grouped activity query.
      def project_rows
        by_project = experiments.group_by(&:project_id)
        overdue = overdue_tasks.group_by { |t| t.experiment.project_id }
        last = ::Activity.where(project_id: projects.map(&:id)).group(:project_id).maximum(:created_at)
        projects.map do |project|
          all = by_project.fetch(project.id, [])
          status = project.done_at ? 'Done' : project.started_at ? 'In progress' : 'Not started'
          { project: project, status: status, done: all.count(&:done_at), total: all.size,
            overdue: overdue.fetch(project.id, []).size, last: last[project.id] }
        end
      end

      # One entry per team member: open and overdue tasks they are designated to, and their last activity in the team.
      def members
        ids = open_tasks.map(&:id)
        overdue = overdue_tasks.map(&:id)
        designated = ::UserMyModule.where(my_module_id: ids).pluck(:user_id, :my_module_id).group_by(&:first)
        last = ::Activity.where(team_id: @team.id).group(:owner_id).maximum(:created_at)
        @team.users.order(:full_name, :id).map do |member|
          mine = designated.fetch(member.id, []).map(&:last).uniq
          { user: member, open: mine.size, overdue: (mine & overdue).size, last: last[member.id] }
        end
      end
    end
  end
end
