# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  module Reports
    # The weekly inventory check, for one team. Read-only: the lab manager works through it.
    # Owner 2026-12-28: only "Cells too long at -80 C" and "Boxes and stock disagree" are real notices (they count in the Monday
    # notice); "Open bottles" is information; the rest is housekeeping, never counted. "New list options" was noise (dropped).
    class Audit
      # what everyone in the lab must be able to do in every project, experiment and task
      TASK_RIGHTS = [::PermissionExtends::MyModulePermissions::UPDATE_DESCRIPTION, ::PermissionExtends::MyModulePermissions::REPOSITORY_ROWS_ASSIGN, ::PermissionExtends::MyModulePermissions::STOCK_CONSUMPTION_UPDATE].freeze
      INVENTORY_RIGHTS = [::PermissionExtends::RepositoryPermissions::READ, ::PermissionExtends::RepositoryPermissions::ROWS_UPDATE].freeze

      # inventory_ids: only these inventories (the Lab view passes the ones its reader may see); nil = all of the team's.
      def initialize(team, inventory_ids: nil)
        @team = team
        @inventory_ids = inventory_ids
      end

      # The three counts the Lab view shows (home_dashboards.rb), without building the other sections.
      def needs_action
        { cold: cold[:rows].size, boxes: boxes[:rows].size, holding: holding[:rows].count { |row| row.first.is_a?(Hash) } }
      end

      def title = "Weekly inventory check: #{@team.name}"
      def notes = []
      def points = [cold, boxes].sum { |part| part[:rows].size }
      def sections
        @sections ||= [cold, boxes, open_bottles, holding,
                       duplicates.merge(heading: 'Housekeeping', intro: 'Not counted in the Monday notice: tidy up when there is time.'),
                       orphans, expired, closed, obsolete_terms]
      end

      private

      def section(title, headers, rows) = { title: title, headers: headers, rows: rows }
      def routes = Rails.application.routes.url_helpers
      def item(row) = { text: "#{row.name} (#{row.code})", url: routes.repository_path(row.repository_id, landing_page: true, row_id: row.id) }
      def inventories
        all = ::Repository.where(team_id: @team.id, archived: false)
        @inventory_ids ? all.where(id: @inventory_ids) : all
      end

      def counted_inventory?(repository_id) = @inventory_ids.nil? || @inventory_ids.include?(repository_id)
      def rows = ::RepositoryRow.where(repository_id: inventories.select(:id), archived: false).includes(:repository).order(:repository_id, :id)

      def slots
        @slots ||= ::StorageLocationRepositoryRow.kept.joins(:storage_location).merge(::StorageLocation.kept)
                                                 .where("storage_locations.metadata->>'display_type' = 'grid' AND storage_location_repository_rows.metadata->'position' IS NOT NULL")
                                                 .group(:repository_row_id).count
      end

      # Stock follows the box slots (stock_from_slots.rb), so what is left for a person: vials used with "slot not known" whose slot
      # still looks filled, items in boxes without stock, and older data with fewer in stock than in the boxes. Whatever "Monitor
      # stock" says (a box that disagrees with the stock is a real problem either way).
      def boxes
        items = ::RepositoryRow.where(id: slots.keys, archived: false, repository_id: inventories.select(:id)).includes(:repository).order(:repository_id, :id)
        list = items.filter_map do |row|
          count = slots[row.id].to_i
          unknown = StockFromSlots.open_unknown(row.id)
          snap = StockGuards.snapshot(StockGuards.stock_value_id(row.id))
          todo = if unknown.positive? then "#{unknown} used with slot not known: free #{unknown == 1 ? 'its slot' : 'their slots'} in the box"
                 elsif snap.nil? then 'in boxes but no stock: set the stock and its unit'
                 elsif ItemUses.counted?(snap.unit) && snap.amount < count then 'fewer in stock than in the boxes: check the box'
                 end
          next unless todo

          [item(row), row.repository.name, snap ? ItemUses.amount_text(snap.amount, snap.unit) : 'none', count, todo]
        end
        section('Boxes and stock disagree', ['Item', 'Inventory', 'Stock', 'Slots filled', 'What to do'], list)
      end

      # Information (owner 2026-12-28: a view of open bottles): every item marked in use, since when and by whom.
      def open_bottles
        list = inventories.flat_map do |repository|
          column = InUse.since_column(repository)
          next [] unless column

          by = InUse.by_column(repository)
          ::RepositoryRow.where(repository_id: repository.id, archived: false)
                         .where(id: ::RepositoryCell.where(repository_column_id: column.id).select(:repository_row_id)).order(:id)
                         .map { |row| [item(row), repository.name, InUse.since(row, column)&.iso8601, (by && InUse.person(row, by)) || ''] }
        end
        section('Open bottles', ['Item', 'Inventory', 'In use since', 'In use by'], list.sort_by { |r| r[2].to_s })
      end

      # Information only (not counted in the Monday notice): the mail-in box timer's overdue items and its configuration problems.
      def holding
        rows = []
        case HoldingBox.status
        when :not_found then rows << ['OBT_HOLDING_BOX matches no box: set it to the mail-in box code (SL…) and restart the jobs', '', '', '']
        when :ok
          box = HoldingBox.box
          if box.team_id == @team.id
            late = HoldingBox.overdue(box, HoldingBox.zone.today)
            rows << ['OBT_LAB_MANAGER_EMAIL is not set: nobody gets the daily summary', '', '', ''] if late.any? && ENV['OBT_LAB_MANAGER_EMAIL'].to_s.strip.empty?
            late.each do |placement, age|
              next unless counted_inventory?(placement.repository_row.repository_id)

              rows << [item(placement.repository_row), placement.repository_row.repository.name, HoldingBox.start_date(placement).iso8601, age]
            end
          end
        end
        section('Mail-in box: bank and discard', ['Item', 'Inventory', 'Placed on', 'Days in the box'], rows)
      end

      # Options of ontology-bound columns whose UBERON / CL term became obsolete in the loaded release (ontology.rb). Information only:
      # nothing is changed automatically; the replacement, when the ontology gives one, is shown.
      def obsolete_terms
        rows = []
        if defined?(OpenbenchTaskLayout::Ontology) && ::ActiveRecord::Base.connection.table_exists?('obt_option_terms')
          OpenbenchTaskLayout::Ontology.obsolete_options.each do |o|
            next unless o[:column].repository.team_id == @team.id

            rows << ["#{o[:option].data} (#{o[:curie]})", o[:column].repository.name, o[:column].name, o[:replaced_by] || 'no replacement given']
          end
        end
        section('Obsolete ontology terms', ['Option', 'Inventory', 'Column', 'Replaced by'], rows)
      end

      def cold
        late = Minus80.overdue.select { |row, _| row.repository.team_id == @team.id && counted_inventory?(row.repository_id) }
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
            InventoryReminderNotification.to_owners(team, title: 'Weekly inventory check',
                                                          message: "<a href=\"#{url}\">#{points} #{'point'.pluralize(points)} to look at</a> (cells at -80 C, boxes and stock)")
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
