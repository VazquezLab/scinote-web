# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  module Reports
    # The weekly inventory check, for one team. Read-only: the lab manager works through it.
    class Audit
      # what everyone in the lab must be able to do in every project, experiment and task
      TASK_RIGHTS = [::PermissionExtends::MyModulePermissions::UPDATE_DESCRIPTION, ::PermissionExtends::MyModulePermissions::REPOSITORY_ROWS_ASSIGN, ::PermissionExtends::MyModulePermissions::STOCK_CONSUMPTION_UPDATE].freeze
      INVENTORY_RIGHTS = [::PermissionExtends::RepositoryPermissions::READ, ::PermissionExtends::RepositoryPermissions::ROWS_UPDATE].freeze

      def initialize(team) = @team = team

      def title = "Weekly inventory check: #{@team.name}"
      def notes = []
      def points = sections.sum { |part| part[:rows].size }
      def sections = @sections ||= [boxes, cold, duplicates, orphans, expired, options, closed]

      private

      def section(title, headers, rows) = { title: title, headers: headers, rows: rows }
      def routes = Rails.application.routes.url_helpers
      def item(row) = { text: "#{row.name} (#{row.code})", url: routes.repository_path(row.repository_id, landing_page: true, row_id: row.id) }
      def inventories = ::Repository.where(team_id: @team.id, archived: false)
      def rows = ::RepositoryRow.where(repository_id: inventories.select(:id), archived: false).includes(:repository).order(:repository_id, :id)

      def slots
        @slots ||= ::StorageLocationRepositoryRow.kept.joins(:storage_location).merge(::StorageLocation.kept)
                                                 .where("storage_locations.metadata->>'display_type' = 'grid' AND storage_location_repository_rows.metadata->'position' IS NOT NULL")
                                                 .group(:repository_row_id).count
      end

      def boxes
        managed = inventories.where('LOWER(name) IN (?)', ItemUses.grid_inventories.presence || ['']).pluck(:id)
        off = ItemMonitoring.where(monitored: false).pluck(:item_id)
        unknown = ItemUse.live.where('unknown_quantity > 0').group(:item_id).sum(:unknown_quantity)
        cells = ::RepositoryCell.where(value_type: 'RepositoryStockValue').joins(:repository_row).merge(rows.unscope(:includes, :order))
                                .where('repository_rows.repository_id IN (?) OR repository_rows.id IN (?)', managed.presence || [0], slots.keys.presence || [0])
                                .includes({ repository_row: :repository }, value: :repository_stock_unit_item)
        list = cells.filter_map do |cell|
          unit = cell.value.repository_stock_unit_item&.data
          count = slots[cell.repository_row_id].to_i
          next if off.include?(cell.repository_row_id) || !ItemUses.counted?(unit) || count == cell.value.amount

          [item(cell.repository_row), cell.repository_row.repository.name, ItemUses.amount_text(cell.value.amount, unit), count, unknown[cell.repository_row_id].to_i]
        end
        section('Boxes and stock disagree', ['Item', 'Inventory', 'Stock', 'Slots filled', 'Used with slot not known'], list)
      end

      def cold
        late = Minus80.overdue.select { |row, _| row.repository.team_id == @team.id }
        section('Cells too long at -80 °C', ['Item', 'Inventory', 'Move_By', 'Status'], late.map { |row, date| [item(row), row.repository.name, date&.iso8601 || 'missing', ItemUses.status(row)] })
      end

      def duplicates
        key = "LOWER(REGEXP_REPLACE(repository_rows.name, '\\s+', '', 'g'))"
        plain = rows.unscope(:includes, :order)
        twice = plain.group(:repository_id, Arel.sql(key)).having('COUNT(*) > 1').pluck(:repository_id, Arel.sql(key)).to_set
        list = twice.empty? ? [] : rows.where("#{key} IN (?)", twice.map(&:last)).select { |row| twice.include?([row.repository_id, row.name.downcase.gsub(/\s+/, '')]) }
        section('Same name twice in one inventory', %w(Item Inventory), list.map { |row| [item(row), row.repository.name] })
      end

      def orphans
        names = ItemUses.words('OBT_PARENT_INVENTORIES', 'Samples,Cell_Lines,Cell_Lots')
        lots = with_option('row_type', 'lot').select(:id)
        list = rows.where.missing(:parent_connections).where(repository_id: inventories.where('LOWER(name) IN (?)', names.presence || ['']).select(:id))
                   .or(rows.where.missing(:parent_connections).where(id: lots))
        section('No parent', %w(Item Inventory), list.map { |row| [item(row), row.repository.name] })
      end

      # Items whose list or status column `name` says `word`.
      def with_option(name, word)
        base = ::RepositoryRow.joins(repository_cells: :repository_column).where('LOWER(repository_columns.name) = ?', name)
        list = base.joins("JOIN repository_list_values v ON v.id = repository_cells.value_id AND repository_cells.value_type = 'RepositoryListValue' " \
                          'JOIN repository_list_items o ON o.id = v.repository_list_item_id').where('LOWER(TRIM(o.data)) = ?', word)
        status = base.joins("JOIN repository_status_values v ON v.id = repository_cells.value_id AND repository_cells.value_type = 'RepositoryStatusValue' " \
                            'JOIN repository_status_items o ON o.id = v.repository_status_item_id').where('LOWER(TRIM(o.status)) = ?', word)
        ::RepositoryRow.where(id: list.select(:id)).or(::RepositoryRow.where(id: status.select(:id)))
      end

      def expired
        cells = ::RepositoryCell.joins(:repository_column).where(repository_columns: { data_type: 'RepositoryDateValue' }).where("LOWER(repository_columns.name) = 'expires'")
                                .where(repository_row_id: rows.unscope(:includes, :order).where(id: with_option('status', 'available').select(:id)).select(:id))
                                .includes(:value, repository_row: :repository)
        list = cells.select { |cell| cell.value.data.to_date < Minus80.today }
        section('Expired but Available', ['Item', 'Inventory', 'Expires'], list.map { |cell| [item(cell.repository_row), cell.repository_row.repository.name, cell.value.data.to_date.iso8601] })
      end

      def options
        list = [[::RepositoryListItem, :data], [::RepositoryStatusItem, :status]].flat_map do |model, name|
          model.joins(repository_column: :repository).where(repositories: { id: inventories.select(:id) }).where(created_at: 7.days.ago..)
               .includes(:created_by, repository_column: :repository).order(:id)
               .map { |option| [option.repository_column.repository.name, option.repository_column.name, option.public_send(name), option.created_by&.full_name, option.created_at] }
        end
        section('New list options (last 7 days)', ['Inventory', 'Column', 'Option', 'By', 'When'], list)
      end

      # Everything must be open to everyone: the team's role on it, and any personal role, include the rights above.
      def closed
        projects = ::Project.where(team_id: @team.id, archived: false)
        experiments = ::Experiment.where(project_id: projects.select(:id), archived: false)
        tasks = ::MyModule.where(experiment_id: experiments.select(:id), archived: false)
        list = [['Project', projects, TASK_RIGHTS], ['Experiment', experiments, TASK_RIGHTS], ['Task', tasks, TASK_RIGHTS], ['Inventory', inventories, INVENTORY_RIGHTS]]
        rows = list.flat_map do |kind, scope, rights|
          full = ::UserRole.where('permissions @> ARRAY[?]::varchar[]', rights).select(:id)
          type = scope.klass.polymorphic_name
          open = ::TeamAssignment.where(assignable_type: [type, scope.klass.name].uniq, team_id: @team.id, user_role_id: full).select(:assignable_id)
          shut = scope.where.not(id: open).order(:id).map { |thing| [kind, link(kind, thing), 'the team', 'no role that can edit'] }
          personal = ::UserAssignment.where(assignable_type: [type, scope.klass.name].uniq, assignable_id: scope.select(:id), team_id: @team.id)
                                     .where.not(user_role_id: full).includes(:user, :user_role, :assignable)
          shut + personal.map { |own| [kind, link(kind, own.assignable), own.user.full_name, own.user_role.name] }
        end
        section('Not open to everyone in the lab', ['Kind', 'Name', 'For', 'Role'], rows)
      end

      def link(kind, thing)
        url = { 'Project' => :project_path, 'Experiment' => :my_modules_experiment_path, 'Task' => :protocols_my_module_path, 'Inventory' => :repository_path }.fetch(kind)
        { text: thing.name, url: routes.public_send(url, thing.id) }
      end

      class << self
        # Monday morning: one notice per team that has something to do.
        def weekly
          ::Team.find_each do |team|
            points = new(team).points
            next if points.zero?

            url = Rails.application.routes.url_helpers.obt_audit_path(team: team.id)
            InventoryReminderNotification.to_owners(team, title: 'Weekly inventory check', message: "<a href=\"#{url}\">#{points} #{'point'.pluralize(points)} to look at</a>")
          rescue StandardError => e
            Rails.logger.error("[obt] weekly inventory check of team #{team.id} failed: #{e.class}: #{e.message}")
          end
        end

        def schedule(scheduler)
          scheduler.cron("0 7 * * 1 #{Minus80.zone.tzinfo.name}", tag: 'obt_weekly_audit') { ActiveRecord::Base.connection_pool.with_connection { weekly } }
        end
      end
    end
  end
end
