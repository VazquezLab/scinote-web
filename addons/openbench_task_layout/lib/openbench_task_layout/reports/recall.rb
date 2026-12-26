# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  module Reports
    # Recall report: everything made from an item, and every task any of it reached. Read-only, for every member of the team.
    # Follows current and removed parent-child links (obt_link_history): an edit cannot hide a past exposure.
    class Recall
      TASK = ['Project', 'Experiment', 'Task'].freeze

      def initialize(item, user)
        @root = item
        @user = user
        @teams = user.teams.pluck(:id)
      end

      def title = "Recall report: #{@root.name}"
      def notes = ['Assigned means presumed exposed until ruled out. Removed links are listed too. Items and tasks of other teams are not.']

      def sections
        walk
        load_items
        @uses = ItemUse.where(item_id: @found.keys, team_id: @teams).order(:id).to_a
        load_tasks
        [items, used, native, shipped, history, assigned, mentioned]
      end

      private

      def section(title, headers, rows) = { title: title, headers: headers, rows: rows }

      # @found: id => { level:, removed:, name: }. Current links first; then everything reachable once removed links count too.
      def walk
        @found = { @root.id => { level: 0, removed: false } }
        [false, true].each do |with_removed|
          frontier = @found.keys
          until frontier.empty?
            links = ::RepositoryRowConnection.where(parent_id: frontier).pluck(:parent_id, :child_id).map { |pair| [*pair, false, nil, nil] }
            if with_removed
              links += LinkHistory.where(kind: 'parent_child', item_id: frontier).where.not(child_item_id: nil)
                                  .pluck(:item_id, :child_item_id, :child_item_name, :team_id).map { |parent, child, name, team| [parent, child, true, name, team] }
            end
            team_of = ::RepositoryRow.where(id: links.map(&:second)).joins('JOIN repositories r ON r.id = repository_rows.repository_id') # deleted inventories too
                                     .pluck('repository_rows.id', 'r.team_id').to_h
            frontier = links.filter_map do |parent, child, removed, name, team|
              next if @found[child] || @teams.exclude?(team_of[child] || team)

              @found[child] = { level: @found[parent][:level] + 1, removed: removed || @found[parent][:removed], name: name }
              child
            end
          end
        end
      end

      def load_items
        @items = ::RepositoryRow.where(id: @found.keys).includes(:repository).index_by(&:id)
        @stock = ::RepositoryCell.where(repository_row_id: @found.keys, value_type: 'RepositoryStockValue').includes(value: :repository_stock_unit_item)
                                 .to_h { |cell| [cell.repository_row_id, cell.value] }
      end

      def load_tasks
        @links = ::MyModuleRepositoryRow.where(repository_row_id: @found.keys).includes(:repository_stock_unit_item).order(:id).to_a
        @removed = LinkHistory.where(kind: 'assignment', item_id: @found.keys, team_id: [*@teams, nil]).order(:id).to_a
        @mentions = ItemMention.where(item_id: @found.keys, team_id: @teams).order(:id).to_a
        by_use = @uses.flat_map { |use| [use.ledger_id, use.undo_ledger_id] }.compact
        @ledger = ::RepositoryLedgerRecord.where(repository_stock_value_id: @stock.values.map(&:id), reference_type: 'MyModuleRepositoryRow')
                                          .where.not(id: by_use).includes(:user).order(:id).to_a
        ids = [@links.map(&:my_module_id), @removed.map(&:task_id), @mentions.map(&:task_id), @uses.map(&:task_id), @ledger.map { |row| task_of(row) }].flatten.compact.uniq
        @tasks = ::MyModule.unscoped.where(id: ids).includes(experiment: :project).index_by(&:id)
        [@links, @removed, @mentions, @uses, @ledger].each do |list|
          list.reject! do |row|
            ledger = row.is_a?(::RepositoryLedgerRecord)
            task = @tasks[ledger ? task_of(row) : task_id(row)]
            team = task ? task.experiment.project.team_id : (row.my_module_references&.dig('team_id') if ledger)
            # rows from before team_id was recorded count only through their task, when it still exists
            team ? @teams.exclude?(team) : row.is_a?(LinkHistory) && row.team_id.nil?
          end
        end
      end

      def task_of(ledger) = ledger.my_module_references&.dig('my_module_id')
      def task_id(row) = row.is_a?(::MyModuleRepositoryRow) ? row.my_module_id : row.task_id

      def item(id)
        row = @items[id]
        text = row ? "#{row.name} (#{row.code})" : "#{@found.dig(id, :name) || 'Unknown'} (deleted)"
        row ? { text: text, url: routes.repository_path(row.repository_id, landing_page: true, row_id: id) } : text
      end

      def task(id, name = nil)
        row = @tasks[id]
        return ['', '', "#{name || 'Unknown'} (deleted)"] unless row

        [row.experiment.project.name, row.experiment.name,
         { text: "#{row.name} (#{row.code})#{' (archived)' if row.archived_branch?}", url: routes.protocols_my_module_path(id) }]
      end

      def routes = Rails.application.routes.url_helpers

      def items
        places = ::StorageLocationRepositoryRow.kept.where(repository_row_id: @found.keys).joins(:storage_location).merge(::StorageLocation.kept)
                                               .includes(:storage_location).group_by(&:repository_row_id)
        open = places.values.flatten.map(&:storage_location).uniq.select { |box| @user.teams.any? { |team| ItemUses.box_readable?(@user, team, box) } }
        section('Items', ['Level', 'Item', 'Inventory', 'Status', 'Stock', 'Places', 'State', 'Link'], @found.map do |id, facts|
          row = @items[id]
          stock = @stock[id]
          where = Array(places[id]).select { |place| open.include?(place.storage_location) }.map { |place| [place.storage_location.name, place.human_readable_position].compact.join(' ') }
          [facts[:level], item(id), row&.repository&.name, (ItemUses.status(row) if row), (ItemUses.amount_text(stock.amount, stock.repository_stock_unit_item&.data.to_s) if stock),
           where.join(', '), state(row), (facts[:removed] ? 'link removed later' : '')]
        end)
      end

      def state(row)
        return 'deleted' unless row

        row.repository.nil? ? 'inventory deleted' : ('archived' if row.archived?).to_s
      end

      def used
        section('Used', ['Item', *TASK, 'Use', 'By', 'When', 'Comment'], @uses.reject(&:undone?).map do |use|
          [item(use.item_id), *task(use.task_id, use.task_name), ItemUses.text(use), use.user_name, use.created_at, use.comment]
        end)
      end

      # Core's Consume, matched by ledger row: what no recorded use wrote.
      def native
        live = @ledger.group_by { |row| [item_of(row), task_of(row)] }.select { |_, rows| rows.sum(&:amount).positive? }
        section('Consumed with SciNote\'s own Consume', ['Item', *TASK, 'Total', 'By', 'Last change'], live.map do |(item_id, task_id), rows|
          [item(item_id), *task(task_id), ItemUses.amount_text(rows.sum(&:amount), rows.last.unit.to_s), rows.filter_map { |row| row.user&.full_name }.uniq.join(', '), rows.last.created_at]
        end)
      end

      def item_of(ledger)
        @value_items ||= @stock.to_h { |id, value| [value.id, id] }
        @value_items[ledger.repository_stock_value_id]
      end

      def shipped
        sent = @uses.select { |use| use.recipient.present? || use.destination.present? }
        section('Sent to someone else', ['Item', 'Recipient', 'Destination', 'Use', *TASK, 'By', 'When', 'Undone'], sent.map do |use|
          [item(use.item_id), use.recipient, use.destination, ItemUses.text(use), *task(use.task_id, use.task_name), use.user_name, use.created_at, undone(use)]
        end)
      end

      def undone(use) = use.undone? ? "undone by #{use.undone_by_name} (#{use.undo_reason})" : ''

      def history
        rows = @uses.select(&:undone?).map { |use| [item(use.item_id), *task(use.task_id, use.task_name), "#{ItemUses.text(use)}: #{undone(use)}", use.undone_at] }
        zero = @ledger.group_by { |row| [item_of(row), task_of(row)] }.reject { |_, list| list.sum(&:amount).positive? }
        rows += zero.map { |(item_id, task_id), list| [item(item_id), *task(task_id), 'consumption corrected to 0', list.last.created_at] }
        section('Undone or corrected to 0', ['Item', *TASK, 'What', 'When'], rows)
      end

      def assigned
        rows = @links.map { |link| [item(link.repository_row_id), *task(link.my_module_id), 'assigned', link.created_at] }
        rows += @removed.map { |link| [item(link.item_id), *task(link.task_id, link.task_name), "assignment removed by #{link.user_name || 'unknown'}", link.created_at] }
        section('Assigned: presumed exposed until ruled out', ['Item', *TASK, 'Link', 'When'], rows)
      end

      def mentioned
        known = (@uses.map { |use| [use.item_id, use.task_id] } + @links.map { |link| [link.repository_row_id, link.my_module_id] } +
                 @removed.map { |link| [link.item_id, link.task_id] } + @ledger.map { |row| [item_of(row), task_of(row)] }).to_set
        lines = @mentions.reject { |line| known.include?([line.item_id, line.task_id]) }
        sources = ItemMentions::SOURCES.keys.index_with { |place| ItemMentions.sources(place, lines.select { |line| line.place == place }.map(&:place_id), body: false) }
        rows = lines.map do |line|
          source = sources[line.place][line.place_id]
          state = if line.deleted_at || source.nil? || source['discarded_at'] then 'text deleted' # a deleted result keeps its texts
                  elsif line.removed_at then 'mention removed'
                  else ''
                  end
          [item(line.item_id), *task(line.task_id, line.task_name), [WhereUsed::PLACES[line.place], line.parent_name, line.text_name].compact_blank.join(': '),
           line.saved_by_name, line.last_seen_at, state]
        end
        section('Only mentioned: check', ['Item', *TASK, 'Where', 'By', 'When', 'State'], rows)
      end
    end
  end
end
