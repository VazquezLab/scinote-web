# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require_relative 'stock_gate'
require_relative 'link_history'

module OpenbenchTaskLayout
  # Keeps obt_item_mentions in step with the texts: one line per (text, item). Texts are a task's Notes (my_modules.description), step
  # texts and result texts. Whether a line is shown as archived or deleted, and under which names, is worked out when an item card is
  # opened (where_used.rb); the table answers "which text mentions which item, who saved it last" and keeps the last names of texts
  # that are gone. So archiving, discarding, restoring and renaming steps, results and tasks need no hook.
  #
  # record runs in the text's own after_save, in the same transaction: the row lock of that UPDATE makes saves of one text queue up.
  # Lock order: step or result, text row, its lines. Core deletes in this order (the position record locks the parent first) but saves
  # the text first and touches the parent at commit, so a save and a delete at the same moment could deadlock; TextHooks makes saves
  # lock the parent first too.
  #
  # CHECK ON EVERY SCINOTE UPGRADE: README "Upstream dependencies", item mentions.
  module ItemMentions
    MARK = '~rep_item~'
    MAX_ID = (2**63) - 1

    # x = the text's row, t = its task, p = the task's project; parent = step or result.
    TASK = 'LEFT JOIN experiments e ON e.id = t.experiment_id LEFT JOIN projects p ON p.id = e.project_id'
    COMMON = 'x.id AS place_id, t.id AS task_id, t.name AS task_name, p.team_id AS team_id, t.archived AS task_archived, ' \
             'e.archived AS experiment_archived, p.archived AS project_archived, x.updated_at AS updated_at'
    SOURCES = {
      'note' => {
        model: 'MyModule', column: 'description', table: 'my_modules',
        select: "#{COMMON}, x.description AS body, NULL AS parent_id, NULL AS parent_name, NULL AS text_name, NULL AS editor_id, " \
                'false AS text_archived, false AS parent_archived, NULL AS discarded_at',
        from: "my_modules x JOIN my_modules t ON t.id = x.id #{TASK}"
      },
      'step' => {
        model: 'StepText', column: 'text', table: 'step_texts',
        select: "#{COMMON}, x.text AS body, s.id AS parent_id, s.name AS parent_name, x.name AS text_name, " \
                'x.last_modified_by_id AS editor_id, x.archived AS text_archived, s.archived AS parent_archived, NULL AS discarded_at',
        from: 'step_texts x JOIN steps s ON s.id = x.step_id JOIN protocols pr ON pr.id = s.protocol_id ' \
              "LEFT JOIN my_modules t ON t.id = pr.my_module_id #{TASK}"
      },
      'result' => {
        model: 'ResultText', column: 'text', table: 'result_texts',
        select: "#{COMMON}, x.text AS body, r.id AS parent_id, r.name AS parent_name, x.name AS text_name, " \
                'x.last_modified_by_id AS editor_id, x.archived AS text_archived, r.archived AS parent_archived, r.discarded_at AS discarded_at',
        from: "result_texts x JOIN results r ON r.id = x.result_id LEFT JOIN my_modules t ON t.id = r.my_module_id #{TASK}"
      }
    }.freeze

    module_function

    # { place_id => row } of the texts that exist.
    def sources(place, ids, lock: false, body: true)
      return {} if ids.empty?

      source = SOURCES.fetch(place)
      columns = body ? source[:select] : source[:select].sub(/x\.\w+ AS body, /, '')
      sql = ActiveRecord::Base.sanitize_sql_array(["SELECT #{columns} FROM #{source[:from]} WHERE x.id IN (?)#{' FOR UPDATE OF x' if lock}", ids])
      ActiveRecord::Base.uncached { ActiveRecord::Base.lease_connection.select_all(sql).to_a }.index_by { |row| row['place_id'] }
    end

    # Ids of the existing inventory items (not snapshot copies) a text mentions, by core's own token pattern.
    def item_ids(body)
      ids = body.to_s.scan(::SmartAnnotations::TagToHtml::ITEMS_REGEX).filter_map do |_label, type, encoded, _page|
        next unless type == 'rep_item' && encoded.length <= 12

        id = encoded.base62_decode
        id if id.positive? && id <= MAX_ID
      end.uniq
      return [] if ids.empty?

      ::RepositoryRow.unscoped.where(id: ids).joins('JOIN repositories i ON i.id = repository_rows.repository_id')
                     .where("i.type IS DISTINCT FROM 'RepositorySnapshot'").pluck(:id)
    end

    # Brings the lines of one text in step with it. Returns the number of lines written. Repair: only differences, nobody is credited
    # with a save now, times come from the text.
    def record(place, id, source: nil, repair: false)
      return 0 if suspended?

      source ||= sources(place, [id])[id]
      return 0 unless source && source['task_id'] && source['team_id']

      lines = ItemMention.where(place: place, place_id: id)
      mentions = source['body'].to_s.include?(MARK)
      return 0 unless mentions || lines.open.exists?

      now = Time.current
      ids = mentions ? item_ids(source['body']) : []
      gone = lines.open.where.not(item_id: ids)
      written = if place == 'note' && empty_note?(source['body'])
                  gone.update_all(deleted_at: now, deleted_by_name: (StockGate.actor.first&.full_name unless repair))
                else
                  gone.update_all(removed_at: now)
                end
      facts = { task_id: source['task_id'], team_id: source['team_id'], task_name: source['task_name'],
                parent_name: source['parent_name'], text_name: source['text_name'] }
      written + (repair ? fill(lines, ids, facts, place, source) : save(ids, facts, place, source, now))
    end

    def save(ids, facts, place, source, now)
      return 0 if ids.empty?

      user = saver(place, source)
      rows = ids.sort.map do |item_id|
        facts.merge(place: place, place_id: source['place_id'], item_id: item_id, saved_by_id: user&.id, saved_by_name: user&.full_name,
                    first_seen_at: now, last_seen_at: now, removed_at: nil, deleted_at: nil, deleted_by_name: nil, deleted_what: nil)
      end
      ItemMention.upsert_all(rows, unique_by: %i(place place_id item_id), record_timestamps: false,
                                   update_only: rows.first.keys - %i(place place_id item_id first_seen_at))
      rows.size
    end

    def fill(lines, ids, facts, place, source)
      existing = lines.where(item_id: ids).index_by(&:item_id)
      ids.sort.sum do |item_id|
        line = existing[item_id]
        if line.nil?
          user = saver(place, source, live: false)
          # Notes: the task's updated_at says nothing about the text; the collaborative document's does.
          seen = place == 'note' ? NoteDoc.where(my_module_id: source['place_id']).pick(:updated_at) : source['updated_at']
          ItemMention.insert_all([facts.merge(place: place, place_id: source['place_id'], item_id: item_id, saved_by_id: user&.id,
                                              saved_by_name: user&.full_name, first_seen_at: seen || Time.current, last_seen_at: seen)],
                                 record_timestamps: false)
          1
        elsif line.removed_at || line.deleted_at || facts.any? { |name, value| line[name] != value }
          ItemMention.where(id: line.id).update_all(facts.merge(removed_at: nil, deleted_at: nil, deleted_by_name: nil, deleted_what: nil))
        else
          0
        end
      end
    end

    # Notes are saved by the sync server, which names the last editor (internal_controller.rb). Without that name: unknown, never the
    # task's last_modified_by (that can be whoever changed the due date).
    def saver(place, source, live: true)
      user = StockGate.actor.first if live
      user || (::User.find_by(id: source['editor_id']) if place != 'note' && source['editor_id'])
    end

    def empty_note?(html)
      return true if html.blank?

      !html.match?(/<(img|table|hr|details|iframe|input)\b/i) && ActionController::Base.helpers.strip_tags(html).delete("\u00a0").blank?
    end

    # The text's row was just destroyed; its parents still exist (core destroys children first).
    # was: { deleted_at:, deleted_by_name:, deleted_what: } of a result that had been deleted earlier (discarded) and is now removed for good.
    def gone(place, id, parent_name: nil, task_name: nil, by: StockGate.actor.first, was: nil)
      lines = ItemMention.where(place: place, place_id: id).open
      task_id = lines.pick(:task_id)
      return 0 unless task_id

      task_name ||= ::MyModule.unscoped.where(id: task_id).pick(:name)
      changes = { deleted_at: Time.current, deleted_by_name: by&.full_name, task_name: task_name, parent_name: parent_name }.compact.merge(was.to_h)
      lines.update_all(changes)
    end

    # Every text with a mention and every text with an open line, one short transaction each. Returns the number of lines written.
    def repair!
      SOURCES.sum do |place, source|
        ids = source[:model].constantize.unscoped.where("#{source[:column]} LIKE ?", '%~rep\_item~%').pluck(:id) |
              ItemMention.where(place: place).open.distinct.pluck(:place_id)
        ids.sort.sum { |id| repair_text(place, id) }
      end
    end

    def repair_text(place, id)
      ItemMention.transaction do
        source = sources(place, [id], lock: true)[id]
        source ? record(place, id, source: source, repair: true) : gone(place, id, by: nil)
      end
    end

    def suspended? = ActiveSupport::IsolatedExecutionState[:obt_mentions_import].present?

    # Called by the engine in the process that runs core's scheduler (SCINOTE_SCHEDULER_ENABLED=true: the worker).
    def schedule(scheduler)
      scheduler.cron("30 3 * * * #{Minus80.zone.tzinfo.name}", tag: 'obt_item_mentions') do
        ActiveRecord::Base.connection_pool.with_connection do
          Rails.logger.info("[obt] item mentions repaired: #{repair!}")
        end
      end
    end

    module NoteHooks
      extend ActiveSupport::Concern

      included do
        after_save { ItemMentions.record('note', id) if previously_new_record? || saved_change_to_description? }
        # core's results association leaves discarded results out, and their foreign key would block the deletion
        before_destroy { results_include_discarded.where.not(discarded_at: nil).find_each(&:destroy!) }
        after_destroy { ItemMentions.gone('note', id, task_name: name_in_database || name) }
      end
    end

    module TextHooks
      extend ActiveSupport::Concern

      included do
        place, parent = self == ::StepText ? ['step', :step] : ['result', :result]
        key = "#{parent}_id"
        before_create do
          importer = ActiveSupport::IsolatedExecutionState[:obt_mentions_import]
          self.last_modified_by_id = importer.obt_user_id(last_modified_by_id) if importer
        end
        after_save do
          ItemMentions.record(place, id) if previously_new_record? || (saved_changes.keys & ['text', 'name', key]).any?
        end
        before_update { ItemMentions.lock_parents(parent, [self[key], attribute_in_database(key)]) }
        # an archived text has no position record, so core would lock the text first here
        before_destroy(prepend: true) { ItemMentions.lock_parents(parent, [self[key]]) }
        after_destroy do
          name, discarded_at = (parent == :step ? ::Step : ::ResultBase).unscoped.where(id: self[key])
                                                                        .pick(:name, parent == :step ? Arel.sql('NULL') : :discarded_at)
          if discarded_at
            who = LinkHistory.where(kind: 'result_discarded', removed_id: self[key]).pick(:user_name)
            was = { deleted_at: discarded_at, deleted_by_name: who, deleted_what: 'result' }
          end
          ItemMentions.gone(place, id, parent_name: name, was: was)
        end
        # core's text editor locks the text itself before it saves
        prepend(Module.new do
          define_method(:with_lock) do |*args, &block|
            self.class.transaction do
              ItemMentions.lock_parents(parent, [self[key]])
              super(*args, &block)
            end
          end
        end)
      end
    end

    def lock_parents(parent, ids)
      (parent == :step ? ::Step : ::ResultBase).unscoped.where(id: ids.compact.uniq).order(:id).lock.pluck(:id)
    end

    # Who deleted a result: one obt_link_history row per result. Two people deleting it at once: the second does nothing.
    module ResultDiscard
      extend ActiveSupport::Concern

      included do
        after_discard do
          next unless my_module_id

          user, source = StockGate.actor
          facts = ItemMentions.task_facts(my_module_id)
          LinkHistory.upsert({ kind: 'result_discarded', removed_id: id, user_id: user&.id, user_name: user&.full_name, source: source,
                               created_at: discarded_at }.merge(facts), unique_by: %i(kind removed_id), record_timestamps: false)
        end
        prepend(Module.new do
          def discard
            transaction do
              lock! unless changed?
              super
            end
          end
        end)
      end
    end

    def task_facts(task_id)
      name, team_id = ::MyModule.unscoped.where(id: task_id).joins('JOIN experiments e ON e.id = my_modules.experiment_id JOIN projects p ON p.id = e.project_id')
                                .pick('my_modules.name', 'p.team_id')
      { task_id: task_id, task_name: name, team_id: team_id }
    end

    # Core's importer creates texts with the exporter's ids and re-points only some of them afterwards (it skips step texts and does not
    # save result texts). Nothing is recorded until every text of this import points to the imported items.
    module Importer
      # What this import created, in the shape core's loop expects: a template import goes into a project that already has tasks.
      Created = Struct.new(:project_comments, :experiments)

      def import_from_dir(...) = obt_import { super }
      def import_experiment_template_from_dir(...) = obt_import { super }
      def obt_user_id(exported_id) = @user_mappings[exported_id]

      private

      def obt_import(&)
        ActiveSupport::IsolatedExecutionState[:obt_mentions_import] = self
        OpenbenchTaskLayout.with_note_writer(&)
      ensure
        ActiveSupport::IsolatedExecutionState[:obt_mentions_import] = nil
      end

      def update_smart_annotations(team)
        super
        obt_point_texts
      end

      def update_smart_annotations_in_project(project)
        created = project.experiments.where(id: @experiment_mappings.values)
        tasks = ::MyModule.where(experiment_id: created.select(:id))
        super(Created.new(@is_template ? [] : project.project_comments, created))
        obt_point_texts
        obt_record { tasks.where('description LIKE ?', '%~rep\_item~%').pluck(:id).each { |id| ItemMentions.record('note', id) } }
      end

      def obt_point_texts
        { 'step' => [::StepText, @step_text_mappings], 'result' => [::ResultText, @result_text_mappings] }.each do |place, (model, mappings)|
          done = (@obt_pointed ||= Hash.new { |h, k| h[k] = Set.new })[place]
          model.where(id: mappings.values - done.to_a).find_each do |text|
            update_annotation(text.text)
            text.save!
            obt_record { ItemMentions.record(place, text.id) }
            done << text.id
          end
        end
      end

      # Items are pointed to the imported ones here, from the original ids (core's pattern misses a token with a page number). An item that
      # was not part of the export becomes its plain label: its old id may belong to another item here. Core does the rest.
      def update_annotation(text)
        return super unless text.is_a?(String)

        items = text.gsub(::SmartAnnotations::TagToHtml::ITEMS_REGEX) do |token|
          match = Regexp.last_match
          next token unless match[2] == 'rep_item'

          id = @repository_row_mappings[match[3].base62_decode]
          next match[1] unless id

          from = match.begin(3) - match.begin(0) # by position: the label may contain the same characters
          token[0...from] + id.base62_encode + token[(from + match[3].size)..]
        end
        changed = items != text
        text.replace(items) if changed
        rows = @repository_row_mappings
        @repository_row_mappings = {}
        super || changed
      ensure
        @repository_row_mappings = rows if rows
      end

      def obt_record
        importer = ActiveSupport::IsolatedExecutionState[:obt_mentions_import]
        ActiveSupport::IsolatedExecutionState[:obt_mentions_import] = nil
        yield
      ensure
        ActiveSupport::IsolatedExecutionState[:obt_mentions_import] = importer
      end
    end

    def self.install!
      { ::MyModule => NoteHooks, ::StepText => TextHooks, ::ResultText => TextHooks, ::ResultBase => ResultDiscard }.each do |model, hooks|
        model.include(hooks) unless model < hooks
      end
      ::TeamImporter.prepend(Importer) unless ::TeamImporter < Importer
    end
  end
end
