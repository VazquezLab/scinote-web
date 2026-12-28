# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require_relative 'stock_gate'

module OpenbenchTaskLayout
  # Stale stock writes, fixed units, and unassignment of consumed items. Always on.
  #
  # Revision of a stock value = id of its newest ledger row ('0' without one, 'new' when the item has no stock value). Every absolute
  # write must carry the revision its form or REST response was built from; missing, malformed or old = refused, nothing saved.
  # The checks sit in the models (RepositoryStockValue#update_data!, RepositoryCell.create_with_value!,
  # MyModuleRepositoryRow#consume_stock); routes that skip the model when "nothing changed" are checked up front (preflight).
  module StockGuards
    Refused = StockGate::Refused
    StaleStock = StockGate::StaleStock
    CONSUMED = 'my_module_repository_rows.stock_consumption <> 0'
    SNAPSHOT_SQL = <<~SQL.squish
      SELECT v.amount, v.repository_stock_unit_item_id AS unit_id, u.data AS unit,
             (SELECT MAX(l.id) FROM repository_ledger_records l WHERE l.repository_stock_value_id = v.id) AS ledger_id
      FROM repository_stock_values v LEFT JOIN repository_stock_unit_items u ON u.id = v.repository_stock_unit_item_id
      WHERE v.id = ?
    SQL
    Snapshot = Data.define(:amount, :unit_id, :unit, :revision)

    module_function

    # Balance, unit and revision in one statement, so they always belong together. nil when the value does not exist.
    def snapshot(stock_value_id)
      return nil unless stock_value_id

      sql = ActiveRecord::Base.sanitize_sql_array([SNAPSHOT_SQL, stock_value_id])
      row = ActiveRecord::Base.uncached { ActiveRecord::Base.lease_connection.select_one(sql) }
      row && Snapshot.new(amount: row['amount'].to_d, unit_id: row['unit_id'], unit: row['unit'], revision: (row['ledger_id'] || 0).to_s)
    end

    def revision(stock_value_id) = snapshot(stock_value_id)&.revision || 'new'

    # The unit may still change while the item's stock has never moved (owner decision 2026-12-27, e.g. a fresh Duplicate, whose
    # stock is copied from the original): at most the one ledger entry that first set it, no recorded use, no task consumption
    # ever, no box slot. After that the unit decides how stock and slots are counted, so it is fixed.
    def unit_changeable?(row_id)
      value_id = stock_value_id(row_id)
      return true unless value_id

      ::RepositoryLedgerRecord.where(repository_stock_value_id: value_id).count <= 1 &&
        !ItemUse.where(item_id: row_id).exists? &&
        !::MyModuleRepositoryRow.where(repository_row_id: row_id).where.not(stock_consumption: [nil, 0]).exists? &&
        !::StorageLocationRepositoryRow.unscoped.where(repository_row_id: row_id, discarded_at: nil).exists?
    end

    # Id of the item's stock value, read fresh.
    def stock_value_id(repository_row_id)
      ::RepositoryCell.uncached do
        ::RepositoryCell.joins(:repository_column)
                        .where(repository_row_id: repository_row_id, value_type: 'RepositoryStockValue')
                        .where(repository_columns: { data_type: 'RepositoryStockValue' }).pick(:value_id)
      end
    end

    def quantity(amount, unit)
      [amount.to_d.to_s('F').sub(/\.0\z/, ''), unit.presence].compact.join(' ')
    end

    def check_revision!(name, snap, given)
      current = snap&.revision || 'new'
      given = given.to_s if given.is_a?(Integer)
      return if given.is_a?(String) && given == current

      now = snap ? "it is now #{quantity(snap.amount, snap.unit)}" : 'it now has no stock value'
      raise StaleStock, if given.blank?
                          "The stock of #{name} could not be checked (no stock revision was sent): #{now}. Nothing was saved. " \
                            'Open the form again.'
                        else
                          "The stock of #{name} changed since you opened this form: #{now}. Nothing was saved. Open the form again."
                        end
    end

    # One stock write, before core sees it. new_item: created in this same transaction, so nobody can have an older view of it.
    def check_write!(name, column, snap, data, new_item: false, row_id: nil)
      unit = data[:unit_item_id].presence
      attaches_unit = unit && snap&.unit_id.nil?
      changes_unit = unit && snap&.unit_id && unit.to_s != snap.unit_id.to_s
      check_revision!(name, snap, data[:revision]) if !new_item && (data[:amount].present? || attaches_unit || changes_unit || snap.nil?)
      return unless unit

      if snap&.unit_id
        return if unit.to_s == snap.unit_id.to_s

        unless row_id && unit_changeable?(row_id)
          raise Refused, "The stock unit of #{name} is #{snap.unit} and cannot be changed now that its stock has been used or moved. " \
                         'Nothing was saved.'
        end
      end
      return if column.repository_stock_unit_items.exists?(id: unit)

      raise Refused, "The stock unit chosen for #{name} does not exist in this inventory. Nothing was saved."
    end

    # writes: [{ column:, cell: (or nil), value:, revision: }]. A blank value on an existing cell deletes it.
    def preflight!(row, writes)
      writes = writes.select { |write| write[:column]&.repository_stock_value? }
      raise Refused, "The stock of #{row.name} was sent more than once. Nothing was saved." if writes.size > 1

      writes.each do |write|
        snap = snapshot(write[:cell]&.value_id)
        if write[:value].blank?
          next unless write[:cell]

          check_revision!(row.name, snap, write[:revision])
          DeleteGuards.check_items!(::RepositoryRow.where(id: row.id))
        elsif write[:value].respond_to?(:key?)
          check_write!(row.name, write[:column], snap, write[:value], row_id: row.id)
        end
      end
    end

    def snapshot_inventory?(repository_id)
      ::RepositoryBase.unscoped.where(id: repository_id).pick(:type) == 'RepositorySnapshot'
    end

    def kept_inventory!(repository_id)
      return if ::Repository.uncached { ::Repository.exists?(id: repository_id) }

      raise StaleStock, 'This inventory no longer exists. Nothing was saved.'
    end

    module StockValue
      def update_data!(new_data, user, preview: false)
        return super if preview || is_a?(::RepositoryStockConsumptionValue)

        transaction do
          StockGate.take!
          begin
            lock!
          rescue ActiveRecord::RecordNotFound
            raise StaleStock, 'This stock value no longer exists. Nothing was saved. Open the form again.'
          end
          row = repository_cell.repository_row
          next super if StockGuards.snapshot_inventory?(row.repository_id)

          StockGuards.kept_inventory!(row.repository_id)
          snap = StockGuards.snapshot(id)
          StockGuards.check_write!(row.name, repository_cell.repository_column, snap, new_data, row_id: row.id)

          # Core clears the unit when it is omitted: always pass the one to keep (a new one only got here if check_write! allowed it).
          data = { amount: new_data[:amount], unit_item_id: new_data[:unit_item_id].presence || snap.unit_id,
                   comment: new_data[:comment] }
          data[:low_stock_threshold] = new_data[:low_stock_threshold] if new_data.key?(:low_stock_threshold)
          result = super(data, user)
          new_unit = repository_stock_unit_item
          if snap.unit_id && new_unit && new_unit.id != snap.unit_id
            # A unit change: amounts in two units cannot be subtracted (core would write "5 tube -> 21 uL" as +16 uL). One plain entry
            # instead, with no delta; also when only the unit changed (core writes nothing then), so older forms become outdated.
            note = "Unit changed: was #{StockGuards.quantity(snap.amount, snap.unit)}, now #{StockGuards.quantity(amount, new_unit.data)}"
            written = data[:amount].present? && repository_ledger_records.order(:id).last
            if written
              written.update_columns(amount: 0, comment: [note, written.comment.presence].compact.join('. '))
            else
              repository_ledger_records.create!(user: user, amount: 0, balance: amount, unit: new_unit.data, comment: note,
                                                reference: repository_cell.repository_column.repository)
            end
          elsif data[:amount].blank? && snap.unit_id.nil? && new_unit
            # A unit attached without an amount writes no ledger row in core: add one, so older forms become outdated.
            repository_ledger_records.create!(user: user, amount: 0, balance: amount, unit: new_unit.data,
                                              reference: repository_cell.repository_column.repository)
          end
          result
        end
      end
    end

    module FirstStockValue
      def create_with_value!(row, column, data, user)
        return super unless column.repository_stock_value?

        transaction do
          StockGate.take!
          StockGuards.check_first_value!(row, column, data)
          super
        end
      end
    end

    def check_first_value!(row, column, data)
      kept_inventory!(row.repository_id)
      unless column && ::RepositoryRow.exists?(id: row.id) && ::RepositoryColumn.exists?(id: column.id, repository_id: row.repository_id)
        raise StaleStock, 'This item or its Stock column no longer exists. Nothing was saved.'
      end

      check_write!(row.name, column, snapshot(stock_value_id(row.id)), data, new_item: row.obt_new_item?, row_id: row.id) if data.respond_to?(:key?)
    end

    module Item
      extend ActiveSupport::Concern

      included do
        before_create(prepend: true) do
          if repository.is_a?(::Repository)
            StockGate.take!
            StockGuards.kept_inventory!(repository_id) if repository.persisted?
          end
        end
        after_create { @obt_new_item = true }
        after_commit { @obt_new_item = false }
      end

      # Saved for the first time in the transaction that is still open.
      def obt_new_item? = @obt_new_item == true
    end

    module Assignment
      extend ActiveSupport::Concern

      included do
        before_create(prepend: true) { StockGuards.check_assignment!(self) }
        before_save(prepend: true) do
          if stock_consumption_changed? && !@obt_consuming
            raise Refused, 'Stock consumption can only be changed with Consume. Nothing was saved.'
          end
        end
        before_destroy(prepend: true) do
          StockGate.take!
          StockGuards.check_unassign!(::MyModuleRepositoryRow.where(id: id))
        end
      end
    end

    module Consume
      # places: where returned containers are now (ItemUses.check_native!); nil = not said.
      def consume_stock(user, amount, comment = nil, revision: nil, places: nil)
        transaction(requires_new: true) do
          StockGate.take!
          number = StockConsumption.parse_decimal(amount, blank: 0)
          raise Refused, 'The amount is not a number. Nothing was saved.' unless number

          StockGuards.kept_inventory!(repository_row.repository_id)
          snap = StockGuards.snapshot(StockGuards.stock_value_id(repository_row_id))
          raise Refused, "#{repository_row.name} has no stock. Nothing was saved." unless snap

          StockGuards.check_revision!(repository_row.name, snap, revision)
          lock! # the total as it is now, not as it was loaded
          # the change must fit the stock precision (8 decimals); the total is not checked, so an older total with more decimals
          # can still change by an allowed amount (Record use / Undo pass computed totals here)
          raise Refused, ::RepositoryStockValue.decimals_message unless ::RepositoryStockValue.decimals_allowed?(number - stock_consumption.to_d)

          comment = ItemUses.check_native!(self, number, comment, user: user, places: places)
          begin
            @obt_consuming = true
            super(user, number, comment)
          ensure
            @obt_consuming = false
          end
        end
      end
    end

    def check_assignment!(assignment)
      StockGate.take!
      item = ::RepositoryRow.uncached { ::RepositoryRow.find_by(id: assignment.repository_row_id) }
      unless item && ::MyModule.uncached { ::MyModule.exists?(id: assignment.my_module_id) }
        raise StaleStock, 'This item or task no longer exists. Nothing was saved.'
      end

      kept_inventory!(item.repository_id)
    end

    def check_unassign!(assignments)
      consumed = assignments.where(CONSUMED).includes(:repository_row).limit(6).map do |link|
        unit = ::RepositoryStockUnitItem.find_by(id: link.repository_stock_unit_item_id)&.data
        "#{link.repository_row.name}: #{quantity(link.stock_consumption, unit)} consumed in this task."
      end
      return if consumed.empty?

      consumed[5] = 'And others.' if consumed.size > 5
      raise Refused, "#{consumed.join(' ')} Set the consumption to 0 first. Nothing was unassigned."
    end

    # Sharing changes lock the inventory or share row first and unassign items afterwards: take the gate before those locks.
    module GateBeforeSharing
      extend ActiveSupport::Concern

      included do
        if self == ::Repository
          before_save(prepend: true) { StockGate.take! if persisted? && permission_level_changed? }
        else
          before_destroy(prepend: true) { StockGate.take! if shared_object.is_a?(::Repository) }
        end
      end
    end

    # Core's "one Stock column per inventory" is a validation only: run it under the gate, so two creations cannot both pass.
    module StockColumn
      extend ActiveSupport::Concern

      included do
        before_validation(on: :create, prepend: true) do
          if repository_stock_value? && repository.is_a?(::Repository) && self.class.lease_connection.transaction_open?
            StockGate.take!
            StockGuards.kept_inventory!(repository_id) if repository.persisted?
          end
        end
      end
    end

    module UnitItem
      extend ActiveSupport::Concern

      included do
        before_update(prepend: true) { StockGuards.check_unit_free!(self) if data_changed? }
        before_destroy(prepend: true) { StockGuards.check_unit_free!(self) }
      end
    end

    def check_unit_free!(unit)
      StockGate.take!
      return if snapshot_inventory?(unit.repository_column.repository_id)
      return unless ::RepositoryStockValue.exists?(repository_stock_unit_item_id: unit.id)

      raise Refused, "The stock unit #{unit.data_was} is in use and cannot be changed or deleted. Nothing was saved."
    end

    module ServiceCall
      def call = StockGate.service(self) { super }
    end

    module UpdateRowPreflight
      def call
        return super unless valid?

        StockGate.service(self) do
          StockGuards.preflight!(@repository_row, (params[:repository_cells] || {}).map do |column_id, value|
            column = @repository_row.repository.repository_columns.find_by(id: column_id)
            { column: column, value: value, revision: params[:obt_stock_revision],
              cell: column && @repository_row.repository_cells.find_by(repository_column_id: column.id) }
          end)
          super
        end
      end
    end

    module UnassignPreflight
      def call
        return super unless valid?

        StockGate.service(self) do
          if params[:rows_to_unassign].present?
            tasks = if params[:downstream]
                      @my_module.downstream_modules.select { |task| can_assign_my_module_repository_rows?(@user, task) }
                    else
                      [@my_module]
                    end
            StockGuards.check_unassign!(::MyModuleRepositoryRow.joins(:repository_row)
                                                               .where(my_module_id: tasks.map(&:id))
                                                               .where(repository_rows: { repository_id: @repository.id,
                                                                                         id: params[:rows_to_unassign] }))
          end
          super
        end
      end
    end

    # Core undoes a refused unshare itself and warns; tell why. A refused "share with all" change is otherwise silent.
    module ShareWarnings
      def call
        StockGate.collect do |refusals|
          super
          refusals.map(&:message).uniq.each { |text| warnings << ERB::Util.html_escape(text).to_str }
        end
        self
      end
    end

    # Protocol "replace": core removes every assigned item of the task; items the task has consumed or has a recorded use of (also undone or without an amount) must stay. For this one call the
    # task's association method returns only the removable rows.
    module ProtocolReplace
      def destroy_contents(user)
        return super unless in_module?

        task = my_module
        transaction do
          StockGate.take!
          removable = ::MyModuleRepositoryRow.where(my_module_id: task.id)
                                             .where("NOT COALESCE(#{CONSUMED}, FALSE)")
                                             .where.not(repository_row_id: ItemUse.where(task_id: task.id).select(:item_id))
          task.define_singleton_method(:my_module_repository_rows) { removable }
          begin
            super
          ensure
            task.singleton_class.send(:remove_method, :my_module_repository_rows)
            task.association(:my_module_repository_rows).reset
            task.association(:repository_rows).reset
          end
        end
      end
    end

    # --- controllers -------------------------------------------------------------------------------------------------------------

    # Both stock dialogs post to the stock_url they were given: put the revision into it. It is read BEFORE the values shown, so a
    # change in between can only make the dialog outdated, never let it overwrite something it did not show.
    module StockDialogs
      def new
        render_with_revision(:new, 'new')
      end

      def edit
        current = StockGuards.revision(@repository_stock_value&.id)
        @repository_stock_value = @repository_row.reload.repository_stock_value
        return render json: {}, status: :not_found unless @repository_stock_value

        render_with_revision(:edit, current)
      end

      private

      def render_with_revision(template, revision)
        body = JSON.parse(render_to_string(template, formats: [:json]))
        body['stock_url'] = StockGuards.with_revision(body['stock_url'], revision)
        render json: body
      end

      def repository_stock_value_params
        super.merge(revision: params[:obt_stock_revision])
      end

      def create!
        StockGuards.check_first_value!(@repository_row, @repository_column, repository_stock_value_params)
        super
      end
    end

    def with_revision(url, revision)
      uri = URI.parse(url)
      uri.query = Rack::Utils.parse_query(uri.query.to_s).merge('obt_stock_revision' => revision).to_query
      uri.to_s
    end

    module CellRequests
      def update
        cell = @repository_row.repository_cells.find_by(repository_column: @repository_column)
        StockGuards.preflight!(@repository_row, [{ column: @repository_column, cell: cell, value: params[:value],
                                                   revision: params[:obt_stock_revision] }])
        super
      end
    end

    module ItemParams
      private

      def update_params
        super.merge(params.permit(:obt_stock_revision).to_h)
      end
    end

    # Loaded and allowed before the wait for the gate: someone may have moved the box meanwhile.
    module LocationRequests
      %i(update move).each do |action|
        define_method(action) do
          @storage_location.reload
          check_read_permissions
          check_manage_permissions unless performed?
          super() unless performed?
        end
      end
    end

    module RestTaskItems
      def update
        StockGate.request(self) do
          # In the web dialog an emptied amount means 0; a REST request that leaves it out must not give the stock back.
          if repository_row_params[:attributes][:stock_consumption].blank?
            raise Refused, 'stock_consumption is missing (send 0 to clear it). Nothing was saved.'
          end

          @task_inventory_item.consume_stock(current_user, repository_row_params[:attributes][:stock_consumption],
                                             repository_row_params[:attributes][:stock_consumption_comment],
                                             revision: params.dig(:data, :attributes, :stock_revision),
                                             places: ItemUses.places_param(params.dig(:data, :attributes, :stock_return)))
          render jsonapi: @inventory_item, serializer: ::Api::V1::TaskInventoryItemSerializer, show_repository: true,
                 my_module: @task, include: %i(inventory_cells inventory)
        end
      end
    end

    module RestCells
      def update
        preflight(update_inventory_cell_params[:value])
        super
      end

      def destroy
        preflight(nil)
        super
      end

      private

      def preflight(value)
        StockGuards.preflight!(@inventory_item, [{ column: @inventory_cell.repository_column, cell: @inventory_cell, value: value,
                                                   revision: params[:stock_revision] }])
      end
    end

    module RestItems
      def update
        StockGuards.preflight!(@inventory_item, (inventory_cells_params || []).filter_map do |entry|
          cell = @inventory_item.repository_cells.find_by(id: entry[:id]) # core's own lookup, so ids are read the same way
          { column: cell.repository_column, cell: cell, value: entry.dig(:attributes, :value) } if cell
        end)
        super
      end
    end

    module RestStockValue
      extend ActiveSupport::Concern

      included { attributes :amount, :revision }

      def obt_snapshot = @obt_snapshot ||= StockGuards.snapshot(object.id)
      def amount = obt_snapshot ? obt_snapshot.amount : object.amount
      def revision = obt_snapshot&.revision
      def repository_stock_unit_item_id = obt_snapshot ? obt_snapshot.unit_id : object.repository_stock_unit_item_id
    end

    module RestTaskItem
      extend ActiveSupport::Concern

      included { attribute :stock_revision, if: -> { object.repository_stock_cell.present? } }

      # Both in one statement, so a client never pairs an old consumption with a newer revision.
      def obt_consumption
        @obt_consumption ||= ActiveRecord::Base.uncached do
          ::MyModuleRepositoryRow.where(repository_row_id: object.id, my_module_id: instance_options[:my_module].id).pick(
            :stock_consumption,
            Arel.sql('(SELECT COALESCE(MAX(l.id), 0) FROM repository_ledger_records l ' \
                     "JOIN repository_cells c ON c.value_id = l.repository_stock_value_id AND c.value_type = 'RepositoryStockValue' " \
                     'WHERE c.repository_row_id = my_module_repository_rows.repository_row_id)')
          )
        end || []
      end

      def stock_revision = obt_consumption[1]&.to_s
    end

    module RestTaskItemConsumption
      def stock_consumption = obt_consumption[0]
    end

    # Cells written under the gate: the stock, and what the -80 C check decides on (minus80.rb), also when they are first filled or emptied.
    # Status / Move_By (minus80.rb) and Owner / In use since / In use by (in_use.rb): edits wait for the daily checks.
    GATED_NAMES = ['status', 'move_by', 'owner', 'in use since', 'in use by'].freeze
    def self.gated_cell?(column) = column.repository_stock_value? || GATED_NAMES.include?(column.name.to_s.squish.downcase)

    def self.install!
      once = ->(target, mod) { target.include(mod) unless target < mod }
      over = ->(target, mod) { target.prepend(mod) unless target < mod }

      over.call(::RepositoryStockValue, StockValue)
      over.call(::RepositoryCell.singleton_class, FirstStockValue)
      once.call(::RepositoryRow, Item)
      once.call(::MyModuleRepositoryRow, Assignment)
      over.call(::MyModuleRepositoryRow, Consume)
      once.call(::RepositoryStockUnitItem, UnitItem)
      once.call(::RepositoryColumn, StockColumn)
      once.call(::Repository, GateBeforeSharing)
      once.call(::TeamSharedObject, GateBeforeSharing)
      over.call(::Protocol, ProtocolReplace)
      over.call(::RepositoryRows::CreateRepositoryRowService, ServiceCall)
      over.call(::RepositoryRows::UpdateRepositoryRowService, UpdateRowPreflight)
      over.call(::RepositoryRows::MyModuleAssignUnassignService, UnassignPreflight)
      over.call(::RepositoryColumns::UpdateStockColumnService, ServiceCall)
      over.call(::Repositories::MultipleShareUpdateService, ShareWarnings)

      over.call(::RepositoryStockValuesController, StockDialogs)
      over.call(::RepositoryCellsController, CellRequests)
      over.call(::RepositoryRowsController, ItemParams)
      over.call(::StorageLocationsController, LocationRequests)
      over.call(::Api::V1::InventoryCellsController, RestCells)
      over.call(::Api::V1::InventoryItemsController, RestItems)
      over.call(::Api::V1::TaskInventoryItemsController, RestTaskItems)
      once.call(::Api::V1::RepositoryStockValueSerializer, RestStockValue)
      once.call(::Api::V1::TaskInventoryItemSerializer, RestTaskItem)
      over.call(::Api::V1::TaskInventoryItemSerializer, RestTaskItemConsumption)

      # Outermost, so the checks above run inside the request's transaction and gate.
      StockGate.wrap(::RepositoryStockValuesController, :create_or_update)
      StockGate.wrap(::RepositoryCellsController, :update, only: -> { StockGuards.gated_cell?(@repository_column) })
      StockGate.wrap(::StorageLocationsController, :update, :move) # a whole box into or out of a -80 C freezer (minus80.rb)
      StockGate.wrap(::MyModuleRepositoriesController, :create, :update, :batch_destroy)
      StockGate.wrap(::ProtocolsController, :revert, :update_from_parent, :load_from_repository)
      StockGate.wrap(::TeamSharedObjectsController, :update, only: -> { @model.is_a?(::Repository) })
      StockGate.wrap(::RepositoryColumns::StockColumnsController, :create, :update)
      StockGate.wrap(::Api::V1::InventoryCellsController, :create, :update, :destroy,
                     only: -> { StockGuards.gated_cell?(@inventory_column || @inventory_cell.repository_column) })
      StockGate.wrap(::Api::V1::TaskInventoryItemsController, :create, :destroy)
      StockGate.wrap(::Api::V1::InventoryStockUnitItemsController, :create, :update, :destroy)
    end
  end
end
