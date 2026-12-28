# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Whoever creates or duplicates an inventory item becomes its Owner (owner decision 2026-12-27). Owner is a courtesy label, not a
  # permission: an inventory column named "Owner" (list or text; the name squished, any case), read by name like vials.rb does.
  # - created (inline New item, task output, API v1): Owner = the creator, unless one was given;
  # - duplicated: Owner = the person duplicating (replacing the copied one), also when the original had none;
  # - imports (inventory import, team import) are not hooked: Owner is what the file says.
  # A list column gets the person's name as a new option when it has none (matched squished, any case). Setting Owner never fails the
  # create or the duplicate: it runs in its own savepoint and a failure is logged.
  module ItemOwner
    TYPES = %w(RepositoryListValue RepositoryTextValue).freeze
    CAPTURE = :obt_item_owner_new_rows

    module_function

    def column(repository) = named_column(repository, 'owner')

    # A person column (list or text) by name, squished, any case. Also used for "In use by" (in_use.rb).
    def named_column(repository, name)
      repository.repository_columns.where(data_type: TYPES).order(:id).detect { |c| c.name.to_s.squish.casecmp?(name) }
    end

    def label(user) = user&.full_name.to_s.squish.presence

    # replace: false sets Owner only when the item has none (create); true overwrites it (duplicate, "make me the Owner").
    # Returns true when Owner was written.
    def assign!(row, user, replace: false) = person!(row, row && column(row.repository), user, replace: replace)

    # Writes the person's name into a person column. true when written.
    def person!(row, col, user, replace: false)
      name = label(user)
      return false unless col && name

      attempts = 0
      begin
        ::ActiveRecord::Base.transaction(requires_new: true) do
          cell = ::RepositoryCell.find_by(repository_row_id: row.id, repository_column_id: col.id)
          next false if cell && !replace

          value = col.data_type == 'RepositoryListValue' ? list_item!(col, name, user).id : name
          if cell
            next false unless cell.value.data_different?(value)

            cell.value.update_data!(value, user)
          else
            ::RepositoryCell.create_with_value!(row, col, value, user)
          end
          true
        end
      rescue ::ActiveRecord::RecordNotUnique, ::ActiveRecord::RecordInvalid => e
        raise unless e.is_a?(::ActiveRecord::RecordNotUnique) || taken?(e)

        attempts += 1
        retry if attempts < 2 # someone added the same name a moment ago (index or validation): use theirs
        log(row, 'the name was being added twice')
      end
    rescue StandardError => e
      log(row, "#{e.class}: #{e.message}")
    end

    # A fresh query each time (never the association's or the request's query cache): on a retry it must see the other request's option.
    def list_item!(col, name, user)
      # one lookup-and-insert per column at a time: the database has no unique index on (column, label), so two transactions could
      # both pass the validation and add the same name twice (held until the surrounding transaction ends)
      ::ActiveRecord::Base.connection.execute(
        ::ActiveRecord::Base.sanitize_sql_array(['SELECT pg_advisory_xact_lock(hashtext(?))', "obt_list_item_#{col.id}"])
      )
      items = ::RepositoryListItem.where(repository_column_id: col.id)
      ::ActiveRecord::Base.uncached { items.to_a }.detect { |i| i.data.to_s.squish.casecmp?(name) } ||
        items.create!(data: name, created_by: user, last_modified_by: user)
    end

    def taken?(error) = error.record.is_a?(::RepositoryListItem) && error.record.errors.of_kind?(:data, :taken)

    def log(row, why)
      Rails.logger.warn("[obt] Owner not set on inventory item #{row&.id}: #{why}")
      false
    end

    # The items created on this thread/fiber while the block runs (RepositoryRow after_create, below).
    def capture
      before = ActiveSupport::IsolatedExecutionState[CAPTURE]
      ActiveSupport::IsolatedExecutionState[CAPTURE] = rows = []
      yield
      rows
    ensure
      ActiveSupport::IsolatedExecutionState[CAPTURE] = before
    end

    def captured(row) = ActiveSupport::IsolatedExecutionState[CAPTURE]&.push(row)

    # Inside StockGuards' StockGate.service (installed before it, so this sits inside): rolled back with the item.
    module CreateService
      def call
        super.tap do
          # reset: the controller renders this row (the table draws the new row from that answer), so it must show the Owner
          repository_row.repository_cells.reset if succeed? && repository_row&.persisted? && ItemOwner.assign!(repository_row, @user)
        end
      end
    end

    module Duplicate
      private

      def duplicate_row(id)
        ::RepositoryRow.transaction do # joins core's own: the copy and its Owner commit together
          rows = ItemOwner.capture { super }
          original = ::RepositoryRow.find_by(id: id)
          rows.each do |row|
            ItemOwner.assign!(row, @user, replace: true)
            InUse.clear_copy!(row) if defined?(InUse) # an open bottle's copy is not open
            ItemOwner.copy_parents!(original, row, @user) if original
          end
        end
      end
    end

    # A copy is another container of the same thing (owner 2026-12-28: Duplicate copies parents): the original's parent links, not
    # its children. Inside the duplicate's transaction (the connection's counter caches keep both counts).
    def copy_parents!(original, copy, user)
      ::RepositoryRowConnection.where(child_id: original.id).find_each do |link|
        next if ::RepositoryRowConnection.exists?(parent_id: link.parent_id, child_id: copy.id)

        ::RepositoryRowConnection.create!(parent_id: link.parent_id, child_id: copy.id, created_by: user, last_modified_by: user)
      end
    end

    # API v1: before the 201 body is rendered, so it shows the Owner cell.
    module ApiCreate
      def render(*args, **opts)
        row = opts[:jsonapi]
        if action_name == 'create' && opts[:status] == :created && row.is_a?(::RepositoryRow) && ItemOwner.assign!(row, current_user)
          row.repository_cells.reset
        end
        super
      end
    end

    def install!
      ::RepositoryRow.after_create { ItemOwner.captured(self) } unless ::RepositoryRow.instance_variable_get(:@obt_item_owner)
      ::RepositoryRow.instance_variable_set(:@obt_item_owner, true)
      over = ->(target, mod) { target.prepend(mod) unless target < mod }
      over.(::RepositoryRows::CreateRepositoryRowService, CreateService)
      over.(::RepositoryActions::DuplicateRows, Duplicate)
      over.(::Api::V1::InventoryItemsController, ApiCreate)
    end
  end
end
