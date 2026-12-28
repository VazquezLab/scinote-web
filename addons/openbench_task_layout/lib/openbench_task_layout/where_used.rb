# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require_relative 'item_mentions'
require_relative 'item_uses'
require_relative 'monitoring'
require_relative 'vials'

module OpenbenchTaskLayout
  # The item card opened from a task's note or step (core sends my_module_id): when the team selected in the browser cannot see the
  # inventory (it was changed in another tab), the task's team counts, for this request only.
  module CardTeam
    private

    def load_repository_or_snapshot
      if action_name == 'show' && params[:my_module_id].present? && !::Repository.readable_by_user(current_user).exists?(id: params[:repository_id])
        task = ::MyModule.find_by(id: params[:my_module_id])
        if task && can_read_team?(task.team)
          before = current_user.permission_team
          current_user.permission_team = task.team
          current_user.permission_team = before unless can_read_my_module?(task)
        end
      end
      super
    end
  end

  # What the item card's "Where used" panel shows: tasks that used the item, tasks it is assigned to, and texts that mention it.
  # Read-only. Lines belong to the team of their task; every member of that team sees all of them, whatever their role in a project.
  # A fixed number of queries, whatever the number of lines.
  class WhereUsed
    LIMIT = 200
    TASKS = 'JOIN my_modules t ON t.id = a.my_module_id JOIN experiments e ON e.id = t.experiment_id JOIN projects p ON p.id = e.project_id'
    LIVE_USES = 'FROM obt_item_uses x WHERE x.task_id = a.my_module_id AND x.item_id = a.repository_row_id AND x.undone_at IS NULL'
    RECORDED = "COALESCE((SELECT SUM(x.amount) #{LIVE_USES}), 0)"
    PLACES = { 'note' => 'Notes', 'step' => 'Step', 'result' => 'Result' }.freeze

    def initialize(item, user, all: false)
      @item = item
      @user = user
      @teams = user.teams.pluck(:id)
      @limit = all ? nil : LIMIT
      @url = Rails.application.routes.url_helpers
    end

    def as_json(*)
      { item_id: @item.id, used: used, assigned: assigned, mentioned: mentioned, warning: box_warning,
        monitoring: (Monitoring.card(@item) if @teams.include?(@item.repository.team_id)), vials: Vials.new(@item, @user).as_json,
        in_use: (InUse.card(@item, @user) if @teams.include?(@item.repository.team_id) && @item.repository.is_a?(::Repository)),
        aliquots: (Aliquots.card(@item, @user) if @teams.include?(@item.repository.team_id) && @item.repository.is_a?(::Repository)) }
    end

    private

    def section(lines, total) = { total: total, lines: lines }

    # Each recorded use, then per task what core's Consume took beyond them.
    def used
      scope = ItemUse.from('obt_item_uses a').joins(TASKS.sub('a.my_module_id', 'a.task_id')).where('a.item_id' => @item.id, 'p.team_id' => @teams)
      rows = scope.select('a.*, t.name AS task_now, t.archived AS t_archived, e.archived AS e_archived, p.archived AS p_archived')
                  .order(Arel.sql('a.id DESC')).limit(@limit).to_a
      lines = rows.map do |use|
        what = first_true('task' => use.t_archived, 'experiment' => use.e_archived, 'project' => use.p_archived)
        { task: use.task_now, state: what ? 'archived' : 'ok', what: what, url: @url.protocols_my_module_path(use.task_id), text: ItemUses.text(use),
          at: use.created_at, by: use.user_name, comment: use.comment, sent_to: [use.recipient, use.destination].compact.join(', ').presence,
          undone: ({ at: use.undone_at, by: use.undone_by_name, reason: use.undo_reason } if use.undone?) }
      end
      native, native_total = assignments("a.stock_consumption > #{RECORDED}")
      all = lines + native
      section(all.first(@limit || all.size), scope.count + native_total)
    end

    # Only after a use with "slot not known": the boxes show more containers than there are. Goes away once the box is corrected.
    def box_warning
      return unless ItemUse.live.where(item_id: @item.id).where('unknown_quantity > 0').exists?

      stock = ItemUses.stock(@item)
      slots = ItemUses.placements(@item).size
      return unless stock && ItemUses.counted?(stock.unit) && slots > stock.amount

      "The boxes show #{slots}, the stock says #{quantity(stock.amount, stock.unit)}: someone used one without knowing its slot. Correct the box."
    end

    def assignments(condition)
      scope = ::MyModuleRepositoryRow.unscoped.from('my_module_repository_rows a').joins(TASKS)
                                     .where('a.repository_row_id' => @item.id, 'p.team_id' => @teams).where(condition)
      rows = scope.joins('LEFT JOIN repository_stock_unit_items u ON u.id = a.repository_stock_unit_item_id LEFT JOIN users w ON w.id = a.assigned_by_id')
                  .order(Arel.sql('a.created_at DESC, a.id DESC')).limit(@limit)
                  .pluck('t.id', 't.name', 't.archived', 'e.archived', 'p.archived', Arel.sql("a.stock_consumption - #{RECORDED}"), 'u.data', 'a.created_at', 'w.full_name')
      lines = rows.map do |id, name, task_archived, experiment_archived, project_archived, amount, unit, time, who|
        what = first_true('task' => task_archived, 'experiment' => experiment_archived, 'project' => project_archived)
        { task: name, state: what ? 'archived' : 'ok', what: what, url: @url.protocols_my_module_path(id),
          # when and by whom it was assigned; says nothing about a consumption
          **(amount&.positive? ? { text: "used #{ItemUses.amount_text(amount, unit)}" } : { assigned_at: time, assigned_by: who }) }
      end
      [lines, scope.count]
    end

    def assigned
      live, live_total = assignments("COALESCE(a.stock_consumption, 0) <= 0 AND NOT EXISTS (SELECT 1 #{LIVE_USES})")
      removed = LinkHistory.where(kind: 'assignment', item_id: @item.id, task_deleted: true, team_id: @teams)
      dead = removed.order(id: :desc).limit(@limit).map do |row|
        { task: row.task_name, state: 'deleted', what: 'task', deleted_at: row.created_at, deleted_by: row.user_name }
      end
      section((live + dead).sort_by { |line| -(line[:assigned_at] || line[:deleted_at]).to_f }.first(@limit || (live.size + dead.size)),
              live_total + removed.count)
    end

    def mentioned
      scope = ItemMention.where(item_id: @item.id, team_id: @teams, removed_at: nil)
      lines = scope.order(Arel.sql('COALESCE(last_seen_at, first_seen_at) DESC, id DESC')).limit(@limit).to_a
      sources = ItemMentions::SOURCES.keys.index_with do |place|
        ItemMentions.sources(place, lines.select { |line| line.place == place }.map(&:place_id), body: false)
      end
      discards = LinkHistory.where(kind: 'result_discarded', removed_id: sources['result'].values.filter_map { |s| s['parent_id'] if s['discarded_at'] })
                            .pluck(:removed_id, :user_name).to_h
      tasks = ::MyModule.unscoped.where(id: lines.map(&:task_id)).pluck(:id).to_set
      section(lines.map { |line| mention(line, sources[line.place][line.place_id], discards, tasks) }, scope.count)
    end

    def mention(line, source, discards, tasks)
      names = source || line.attributes
      place = [PLACES[line.place], names['parent_name'].presence].compact.join(': ')
      place = "#{place} (#{names['text_name']})" if names['text_name'].present?
      out = { task: names['task_name'], place: place, at: line.last_seen_at, by: line.saved_by_name }
      if source.nil? || line.deleted_at || source['discarded_at']
        discarded = source && source['discarded_at'] && !line.deleted_at
        out.merge(state: 'deleted', what: line.deleted_what || { 'note' => 'notes', 'step' => 'text', 'result' => discarded ? 'result' : 'text' }[line.place],
                  deleted_at: discarded ? source['discarded_at'] : line.deleted_at,
                  deleted_by: discarded ? discards[source['parent_id']] : line.deleted_by_name,
                  task_url: (@url.protocols_my_module_path(line.task_id) if tasks.include?(line.task_id)))
      else
        what = first_true('text' => source['text_archived'], line.place => source['parent_archived'], 'task' => source['task_archived'],
                          'experiment' => source['experiment_archived'], 'project' => source['project_archived'])
        out.merge(state: what ? 'archived' : 'ok', what: what, url: link(line, source))
      end
    end

    # obt_item / obt_text: the page scrolls to the mention and outlines it (_where_used_script.html.erb).
    def link(line, source)
      target = { obt_item: "#{@item.id}-#{@item.id.base62_encode}" }
      return @url.protocols_my_module_path(line.task_id, target) if line.place == 'note'

      target[:obt_text] = line.place_id
      target[:"#{line.place}_id"] = source['parent_id']
      if source['text_archived'] || source['parent_archived']
        @url.archive_my_module_path(line.task_id, target.merge(mode: "#{line.place}s"))
      elsif line.place == 'step'
        @url.protocols_my_module_path(line.task_id, target)
      else
        @url.my_module_results_path(line.task_id, target)
      end
    end

    def first_true(flags) = flags.find { |_, value| value }&.first
    def quantity(amount, unit) = [amount.to_d.to_s('F').sub(/\.0+\z|(?<=\.\d)0+\z/, ''), unit].compact.join(' ')
  end
end
