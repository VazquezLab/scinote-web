# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require_relative 'stock_gate'
require_relative 'stock_guards'
require_relative 'item_owner'

module OpenbenchTaskLayout
  # "In use" for an inventory item (a bottle someone opened), with a weekly "Are you still using it?" (owner decisions 2026-12-27).
  # On in an inventory with a date column "In use since"; an optional person column "In use by" (list or text) names who marked it.
  # Columns found by name, squished, any case, like Owner and Move_By. The clock lives in obt_item_monitoring (in_use_* columns).
  # - Mark in use: In use since = today, In use by = you, and Owner = you when you tick "Make me the Owner".
  # - Still using: the week starts again (any number of times).
  # - Finished: 1 of the item's unit off its stock (never below 0; nothing when it has none), both columns cleared.
  # - Daily job: a week after the last mark, answer or reminder, the Owner gets the reminder (or "In use by", or the lab manager); from
  #   the third reminder in a row without an answer (two weeks unanswered) the lab manager (OBT_LAB_MANAGER_EMAIL, not the PI) gets a copy.
  # Every change runs under StockGate, like manual edits of these columns (stock_guards.rb gated_cell?), so the job never acts on a
  # mark that was just changed.
  module InUse
    SINCE = 'in use since'
    BY = 'in use by'
    WEEK = 7
    ESCALATE_AT = 3 # reminders in a row without an answer: the third comes after two unanswered weeks
    NO_STOCK = 'none' # the card's stock revision when the item had no stock: stock added later makes a Finished from that card outdated
    HISTORY_KEPT = 200
    HISTORY_SHOWN = 12
    CLOCK = %i(in_use_since_seen in_use_confirmed_on in_use_confirmed_by in_use_notice_on in_use_unanswered).freeze

    class << self
      attr_writer :fixed_today # checks only

      def today = @fixed_today || Minus80.today

      def since_column(repository)
        repository.repository_columns.where(data_type: 'RepositoryDateValue').order(:id).detect { |c| c.name.to_s.squish.casecmp?(SINCE) }
      end

      def by_column(repository) = ItemOwner.named_column(repository, BY)

      def since(item, column = since_column(item.repository))
        column && cell(item, column)&.value&.data&.to_date
      end

      def person(item, column)
        value = column && cell(item, column)&.value
        (value.is_a?(::RepositoryListValue) ? value.repository_list_item&.data : value&.data).to_s.squish.presence
      end

      # May this person change it? Items only (not snapshots), not archived, in the inventory's own team (as Canaid reads the team).
      def editable?(user, item) = active?(item) && permitted?(user, item)

      # Item edit rights in the inventory's own team (a person in several teams may have another one selected); Finished of an item with
      # stock also needs stock rights.
      def permitted?(user, item, stock: false)
        repository = ::Repository.find_by(id: item.repository_id)
        return false unless repository.is_a?(::Repository)

        user.permission_team = repository.team if ::UserAssignment.exists?(assignable: repository.team, user: user)
        ability = ItemUses::Ability.new
        ability.can_manage_repository_rows?(user, repository) && (!stock || ability.can_manage_repository_stock?(user, repository))
      end

      # For the item card; nil when the inventory has no "In use since" column.
      def card(item, user)
        column = since_column(item.repository)
        return unless column

        day = since(item, column)
        clock = ItemMonitoring.find_by(item_id: item.id)
        clock = nil unless day && clock&.in_use_since_seen == day
        owner_column = ItemOwner.column(item.repository)
        owner = person(item, owner_column)
        stock = ItemUses.stock(item)
        history = ItemMonitoring.where(item_id: item.id).pick(:in_use_history) || []
        { on: !day.nil?, history: history.last(HISTORY_SHOWN), stock_revision: stock&.revision || NO_STOCK, since: day&.iso8601, by: person(item, by_column(item.repository)),
          confirmed_on: clock&.in_use_confirmed_on&.iso8601, confirmed_by: clock&.in_use_confirmed_by,
          owner: owner, owner_column: !owner_column.nil?, owner_is_you: !owner.nil? && owner.casecmp?(ItemOwner.label(user).to_s),
          by_is_you: (holder = person(item, by_column(item.repository))).present? && holder.casecmp?(ItemOwner.label(user).to_s),
          stock: stock && StockGuards.quantity(stock.amount, stock.unit),
          # what Finished will do, decided here on the exact amount (as take_one! does), not on a float in the browser
          finish_takes: if stock.nil? then nil elsif stock.amount >= 1 then 'one' elsif stock.amount.positive? then 'rest' else 'none' end,
          editable: editable?(user, item) }
      end

      def mark!(item, user, take_owner: false)
        StockGate.transaction do
          item, column = usable!(item)
          day = since(item, column)
          raise StockGate::Refused, "#{item.name} is already in use since #{day.iso8601}. Nothing was saved." if day

          write_date!(item, column, today, user)
          by = by_column(item.repository)
          log_field(item, by, user) if by && ItemOwner.person!(item, by, user, replace: true)
          log_field(item, ItemOwner.column(item.repository), user) if take_owner && ItemOwner.assign!(item, user, replace: true)
          clock!(item, since: today, confirmed_by: ItemOwner.label(user))
          history!(item, 'marked in use', user)
          item.update_columns(last_modified_by_id: user.id, updated_at: Time.current)
        end
      end

      # Someone else's open bottle, now used by `user` (owner 2026-12-28): In use by becomes the user, In use since stays (it is the
      # bottle's age), the weekly clock starts again with the new holder's confirmation, "Make me the Owner" as when marking, a
      # history line, and the previous holder (and the previous Owner if ownership changes) are told in the app.
      # shown / shown_by: the mark date and holder the person's card showed (someone else may have taken it over meanwhile)
      def take_over!(item, user, shown: nil, shown_by: nil, take_owner: false)
        StockGate.transaction do
          item, column = usable!(item)
          day = current!(item, column, shown)
          by = by_column(item.repository) || raise(StockGate::Refused, 'This inventory has no "In use by" column. Nothing was saved.')
          holder = person(item, by)
          me = ItemOwner.label(user).to_s
          raise StockGate::Refused, "You are already using #{item.name}. Nothing was saved." if holder&.casecmp?(me)
          if shown_by.to_s != holder.to_s
            raise StockGate::StaleStock, "#{item.name} is now used by #{holder || 'nobody'} (it changed after you opened it). Nothing was saved. Look again."
          end

          owner_column = ItemOwner.column(item.repository)
          old_owner = owner_column && person(item, owner_column)
          log_field(item, by, user) if ItemOwner.person!(item, by, user, replace: true)
          owner_changed = take_owner && owner_column && ItemOwner.assign!(item, user, replace: true)
          log_field(item, owner_column, user) if owner_changed
          clock!(item, since: day, confirmed_by: me)
          history!(item, "taken over from #{holder || 'nobody'}", user)
          item.update_columns(last_modified_by_id: user.id, updated_at: Time.current)
          tell_taken_over(item, user, [holder, (old_owner if owner_changed)])
        end
      end

      # shown: the "In use since" date the person's card showed (an older card must not act on a newer mark)
      def confirm!(item, user, shown: nil)
        StockGate.transaction do
          item, column = usable!(item)
          day = current!(item, column, shown)
          clock!(item, since: day, confirmed_by: ItemOwner.label(user))
          history!(item, 'still using', user)
        end
      end

      # Returns what happened to the stock, for the answer.
      # shown / revision: the mark date and stock revision the person's card showed
      def finish!(item, user, shown: nil, revision: nil)
        StockGate.transaction do
          item, column = usable!(item)
          day = current!(item, column, shown)
          said = take_one!(item, user, "Finished; was in use since #{day.iso8601}", revision)
          [column, by_column(item.repository)].compact.each do |col|
            found = cell(item, col)
            next unless found

            found.destroy!
            log_field(item, col, user)
          end
          ItemMonitoring.where(item_id: item.id).update_all(CLOCK.index_with { |c| c == :in_use_unanswered ? 0 : nil })
          history!(item, "finished (#{said.sub(/\.\z/, '')})", user)
          item.update_columns(last_modified_by_id: user.id, updated_at: Time.current)
          said
        end
      end

      # ---- the daily check ----
      def run
        sent = 0
        (ensure_open_filters! rescue Rails.logger.warn("[obt] Open bottles filters: #{$!.class}: #{$!.message}"))
        columns = ::RepositoryColumn.joins(:repository).where(data_type: 'RepositoryDateValue')
                                    .where(repositories: { type: 'Repository', archived: false, discarded_at: nil })
                                    .select { |c| c.name.to_s.squish.casecmp?(SINCE) }
        marked = columns.flat_map do |column|
          ::RepositoryCell.where(repository_column_id: column.id).joins(:repository_row).where(repository_rows: { archived: false })
                          .pluck(:repository_row_id)
        end
        # a mark cleared by hand: its clock goes too (checked again under the gate: it may have been marked meanwhile)
        ItemMonitoring.where.not(in_use_since_seen: nil).where.not(item_id: marked).pluck(:item_id).each do |id|
          StockGate.transaction do
            item = ::RepositoryRow.find_by(id: id)
            next if item && active?(item) && since(item)

            ItemMonitoring.where(item_id: id).update_all(CLOCK.index_with { |c| c == :in_use_unanswered ? 0 : nil })
          end
        end
        Rails.logger.warn('[obt] in-use check: OBT_LAB_MANAGER_EMAIL is not set; nobody is told about unanswered items') if ENV['OBT_LAB_MANAGER_EMAIL'].blank?
        marked.uniq.each { |id| sent += 1 if remind!(id) }
        sent
      end

      # One item, read again under the gate. True when a reminder was sent. The reminder jobs and the clock are saved together.
      def remind!(item_id)
        StockGate.transaction do
          item = ::RepositoryRow.find_by(id: item_id)
          column = item && active?(item) && since_column(item.repository)
          day = column && since(item, column)
          next false unless day

          clock = ItemMonitoring.find_by(item_id: item.id)
          if clock.nil? || clock.in_use_since_seen != day # marked or changed by hand: the week starts at that date
            clock!(item, since: day, confirmed_by: nil, on: day)
            clock = ItemMonitoring.find_by(item_id: item.id)
          end
          next false if today < (clock.in_use_notice_on || clock.in_use_confirmed_on || day) + WEEK

          count = clock.in_use_unanswered + 1
          next false unless notify(item, day, count) # nobody to tell: tomorrow again, nothing counted

          ItemMonitoring.where(item_id: item.id).update_all(in_use_notice_on: today, in_use_unanswered: count)
          history!(item, "asked #{ItemOwner.label(recipient(item))} (reminder #{count})", nil)
          true
        end
      rescue StandardError => e
        Rails.logger.error("[obt] in-use check of item #{item_id} failed: #{e.class}: #{e.message}")
        false
      end

      def recipient(item)
        [person(item, ItemOwner.column(item.repository)), person(item, by_column(item.repository))].each do |name|
          found = member_named(item.repository.team, name)
          return found if found
        end
        lab_manager(item.repository.team)
      end

      # The one team member a person column's label stands for (nil if none or ambiguous).
      def member_named(team, name)
        return unless name

        found = ::UserAssignment.where(assignable: team).includes(:user).map(&:user).compact.select { |u| ItemOwner.label(u).to_s.casecmp?(name) }
        found.first if found.one?
      end

      def tell_taken_over(item, user, names)
        people = names.compact.uniq.filter_map { |name| member_named(item.repository.team, name) }.uniq - [user]
        return if people.empty?

        url = Rails.application.routes.url_helpers.repository_path(item.repository_id, landing_page: true, row_id: item.id)
        name = ERB::Util.html_escape(item.name)
        InventoryReminderNotification.to_users(people, title: "#{ERB::Util.html_escape(ItemOwner.label(user))} took over #{name}",
                                                       message: "#{ERB::Util.html_escape(ItemOwner.label(user))} is now using <a href=\"#{url}\">#{name}</a>.")
      end

      OPEN_FILTER = 'Open bottles'

      # A shared saved filter "Open bottles" on every inventory with an "In use since" column (owner 2026-12-28): In use since on or
      # after 2000-01-01, i.e. marked in use (core filters have no "is not empty"). Idempotent; renamed or deleted by people = theirs.
      def ensure_open_filters!
        ::Repository.where(archived: false, discarded_at: nil).find_each { |repository| ensure_open_filter!(repository) }
      end

      def ensure_open_filter!(repository)
        column = since_column(repository)
        return unless column && column.data_type == 'RepositoryDateValue'
        return if ::RepositoryTableFilter.exists?(repository: repository, name: OPEN_FILTER)

        creator = column.created_by || repository.created_by
        return unless creator

        filter = ::RepositoryTableFilter.new(repository: repository, name: OPEN_FILTER, created_by: creator, default_columns: [])
        filter.repository_table_filter_elements.build(repository_column: column, operator: :greater_than_or_equal_to, parameters: { date: '2000-01-01' })
        filter.save!
      rescue ActiveRecord::RecordInvalid => e
        Rails.logger.warn("[obt] Open bottles filter for inventory #{repository.id} not created: #{e.message}")
      end

      def lab_manager(team)
        email = ENV['OBT_LAB_MANAGER_EMAIL'].to_s.strip.presence
        user = email && ::User.find_by('LOWER(email) = ?', email.downcase)
        user if user && ::UserAssignment.exists?(assignable: team, user: user)
      end

      def schedule(scheduler)
        scheduler.cron("15 6 * * * #{Minus80.zone.tzinfo.name}", tag: 'obt_in_use') do
          ActiveRecord::Base.connection_pool.with_connection { Rails.logger.info("[obt] in-use reminders sent: #{run}") }
        end
      end

      # A Duplicate copies every cell: the copy of an open bottle is not open (owner rule: whoever opens it marks it).
      def clear_copy!(row)
        [since_column(row.repository), by_column(row.repository)].compact.each do |col|
          ::RepositoryCell.where(repository_row_id: row.id, repository_column_id: col.id).destroy_all
        end
      end

      def active?(item)
        repository = ::Repository.find_by(id: item.repository_id)
        !item.archived && repository.is_a?(::Repository) && !repository.archived? && repository.discarded_at.nil?
      end

      private

      def current!(item, column, shown)
        day = since(item, column)
        raise StockGate::StaleStock, "#{item.name} is not marked in use (any more). Nothing was saved." unless day
        if shown.present? && shown.to_s != day.iso8601
          raise StockGate::StaleStock, "#{item.name} was marked in use again (since #{day.iso8601}) after you opened it. Nothing was saved. Look again."
        end

        day
      end

      def history!(item, what, user)
        entry = { 'on' => today.iso8601, 'what' => what, 'by' => user && ItemOwner.label(user) }.compact
        list = ((ItemMonitoring.where(item_id: item.id).pick(:in_use_history) || []) + [entry]).last(HISTORY_KEPT)
        ItemMonitoring.upsert({ item_id: item.id, in_use_history: list }, unique_by: :item_id, update_only: [:in_use_history])
      end

      def cell(item, column) = ::RepositoryCell.find_by(repository_row_id: item.id, repository_column_id: column.id)

      # The item read again under the gate (it may have been archived or deleted meanwhile) and its "In use since" column.
      def usable!(item)
        fresh = ::RepositoryRow.find_by(id: item.id)
        raise StockGate::StaleStock, 'This item no longer exists. Nothing was saved.' unless fresh

        repository = ::Repository.find_by(id: fresh.repository_id)
        if fresh.archived || !repository.is_a?(::Repository) || repository.archived? || repository.discarded_at
          raise StockGate::Refused, "#{fresh.name} is archived. Nothing was saved."
        end

        [fresh, since_column(repository) || raise(StockGate::Refused, "This inventory has no \"In use since\" column. Nothing was saved.")]
      end

      def write_date!(item, column, date, user)
        found = cell(item, column)
        found ? found.value.update_data!(date.iso8601, user) : ::RepositoryCell.create_with_value!(item, column, date.iso8601, user)
        log_field(item, column, user)
      end

      def clock!(item, since:, confirmed_by:, on: today)
        ItemMonitoring.upsert({ item_id: item.id, in_use_since_seen: since, in_use_confirmed_on: on, in_use_confirmed_by: confirmed_by,
                                in_use_notice_on: nil, in_use_unanswered: 0 }, unique_by: :item_id, update_only: CLOCK)
      end

      def take_one!(item, user, comment, revision = nil)
        value_id = StockGuards.stock_value_id(item.id)
        snap = StockGuards.snapshot(value_id)
        # the card always sends what it showed (NO_STOCK if it had none); a request without it is outdated too once there is stock
        if (revision.present? || snap) && revision.to_s != (snap ? snap.revision : NO_STOCK)
          raise StockGate::StaleStock, "The stock of #{item.name} changed after you opened it (now #{StockGuards.quantity(snap.amount, snap.unit)}). Nothing was saved. Look again."
        end

        return 'Its stock is not tracked: only the mark was cleared.' unless snap
        return "Its stock was already #{StockGuards.quantity(0, snap.unit)}: only the mark was cleared." unless snap.amount.positive?

        amount = snap.amount >= 1 ? snap.amount - 1 : 0.to_d
        ::RepositoryStockValue.find(value_id).update_data!({ amount: amount, unit_item_id: snap.unit_id, comment: comment, revision: snap.revision }, user)
        repository = item.repository
        ::Activities::CreateActivityService.call(activity_type: :inventory_item_stock_remove, owner: user, subject: repository, team: repository.team,
                                                 message_items: { repository: repository.id, repository_row: item.id, change_amount: (snap.amount - amount).to_s('F'),
                                                                  unit: snap.unit, new_amount: amount.to_s('F'), comment: comment })
        "Stock is now #{StockGuards.quantity(amount, snap.unit)}."
      end

      def log_field(item, column, user)
        ::Activities::CreateActivityService.call(activity_type: :edit_item_field_inventory, owner: user, subject: item, team: item.repository.team,
                                                 message_items: { repository_row: item.id, repository_column: column.id })
      end

      def notify(item, day, count)
        owner = recipient(item)
        url = Rails.application.routes.url_helpers.repository_path(item.repository_id, landing_page: true, row_id: item.id)
        name = ERB::Util.html_escape(item.name)
        unless owner
          Rails.logger.warn("[obt] in-use check: nobody to ask about item #{item.id} (no Owner, In use by or lab manager)")
          return false
        end
        if owner
          InventoryReminderNotification.to_users([owner], title: "Are you still using #{name}?",
                                                  message: "<a href=\"#{url}\">#{name}</a> has been in use since #{day.iso8601}. Open it and choose " \
                                                           'Still using or Finished.')
        end
        manager = lab_manager(item.repository.team)
        return true unless count >= ESCALATE_AT && manager && manager != owner

        weeks = count - 1
        InventoryReminderNotification.to_users([manager], title: "#{name}: no answer for #{weeks} weeks",
                                                  message: "<a href=\"#{url}\">#{name}</a> has been in use since #{day.iso8601}; " \
                                                           "#{ERB::Util.html_escape(owner ? ItemOwner.label(owner) : 'nobody')} has not answered " \
                                                           "\"Are you still using it?\" for #{weeks} weeks.")
        true
      end
    end
  end
end
