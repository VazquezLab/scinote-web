# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Stale "Consume" dialogs on a task's Assigned Items must not drive stock negative without SciNote's "Out of stock!" warning.
  #
  # Core decides that warning only in the browser (repository.vue#updateConsume), from the balance the dialog loaded when it
  # opened (consume_modal), and update_consumption saves without re-checking. A dialog opened before another save (another tab,
  # another person, an inventory edit) therefore saves into negative stock silently; so do two truly concurrent saves.
  #
  # Fix: consume_modal adds the balance and consumption the dialog was computed from to the save URL it returns
  # (obt_seen_stock, obt_seen_consumption); update_consumption locks the task's item row and the stock value (core's own locks,
  # in core's order) and rejects the save (409, nothing saved) when it would take more stock, leave the stock negative, and the
  # dialog's snapshot differs from the locked current values. Otherwise core saves inside the same transaction, so a concurrent
  # save of the same item waits and then sees the changed balance. The page shows the clear message (app/overrides/
  # my_module_repositories/stock_conflict.rb). Requests without a snapshot (other clients) keep core's behaviour.
  #
  # Installed from the engine's to_prepare block (re-applied after every code reload). CHECK ON EVERY SCINOTE UPGRADE, it
  # depends on core MyModuleRepositoriesController#consume_modal (sets @module_repository_row and @stock_value, renders
  # my_modules/repositories/consume_modal.json.jbuilder whose `update_url` the Vue dialog posts to verbatim) and
  # #update_consumption (loads the row with @my_module.my_module_repository_rows.find_by(id: params[:module_row_id]), runs
  # before_action permission checks, saves through MyModuleRepositoryRow#consume_stock, which locks the row (lock!) and then, in
  # deduct_stock_balance, the stock value (repository_row.repository_stock_value.lock!)).
  module StockConsumption
    module StaleDialogGuard
      def consume_modal
        super
        return unless response.status == 200 && @module_repository_row && @stock_value

        body = JSON.parse(response.body)
        uri = URI.parse(body['update_url'].to_s)
        query = Rack::Utils.parse_query(uri.query.to_s).merge(
          'obt_seen_stock' => StockConsumption.decimal_text(@stock_value.amount),
          'obt_seen_consumption' => StockConsumption.decimal_text(@module_repository_row.stock_consumption)
        )
        uri.query = query.to_query
        body['update_url'] = uri.to_s
        self.response_body = body.to_json
      rescue JSON::ParserError, URI::InvalidURIError
        nil # leave core's response untouched (the save then keeps core's behaviour)
      end

      def update_consumption
        seen_stock_param = params[:obt_seen_stock]
        seen_consumption_param = params[:obt_seen_consumption]
        # No snapshot KEY at all = another client (core behaviour); a present key with a null/blank/invalid value is a 422.
        return super unless params.key?(:obt_seen_stock) || params.key?(:obt_seen_consumption)

        seen_stock = StockConsumption.parse_decimal(seen_stock_param)
        seen_consumption = StockConsumption.parse_decimal(seen_consumption_param)
        submitted = StockConsumption.parse_decimal(params[:stock_consumption], blank: 0)
        if seen_stock.nil? || seen_consumption.nil? || submitted.nil?
          return render json: { obt_stock_conflict: true,
                                message: 'The stock could not be checked. Nothing was saved. Open Consume again.' },
                        status: :unprocessable_entity
        end

        # A blank amount from the dialog means 0 (the check above used 0). Pass 0 to core too: core would assign nil and fail in
        # nulify_stock_consumption (nil.zero?) when clearing an existing consumption; 0 is nulled by core itself.
        params[:stock_consumption] = '0' if params[:stock_consumption].to_s.strip.empty?
        conflict = nil
        ActiveRecord::Base.transaction do
          row = @my_module.my_module_repository_rows.find_by(id: params[:module_row_id])
          conflict = StockConsumption.conflict(row, submitted, seen_stock, seen_consumption) if row # nil row: core handles it
          super() unless conflict # core saves inside this transaction, so the locks are held until its commit
        end
        render json: { obt_stock_conflict: true, message: conflict }, status: :conflict if conflict
      end
    end

    # Locks the task's item row, then (only when the save takes more stock, i.e. exactly when core's deduct_stock_balance locks
    # it too) the stock value: core's locks in core's order. Returns the conflict message, or nil when core may save.
    def self.conflict(row, submitted, seen_stock, seen_consumption)
      row.lock!
      current_consumption = row.stock_consumption.to_d
      new_consumption = ::MyModuleRepositoryRow.type_for_attribute(:stock_consumption).cast(submitted).to_d
      delta = new_consumption - current_consumption
      stock_value = row.repository_row.repository_stock_value
      return nil unless delta.positive? && stock_value

      stock_value.lock!
      current_stock = stock_value.amount.to_d
      return nil if current_stock - delta >= 0
      return nil if current_stock == seen_stock && current_consumption == seen_consumption # fresh dialog: core's own warning applied

      conflict_message(row, stock_value, new_consumption)
    end

    def self.decimal_text(value)
      value.to_d.to_s('F')
    end

    # A finite decimal, or nil. blank: the value to use for a blank string / nil (nil = not allowed).
    def self.parse_decimal(value, blank: nil)
      return blank.nil? ? nil : BigDecimal(blank.to_s) if value.nil? || value.to_s.strip.empty?
      return nil unless value.is_a?(String) || value.is_a?(Numeric)

      number = BigDecimal(value.to_s.strip)
      number.finite? ? number : nil
    rescue ArgumentError, TypeError
      nil
    end

    def self.conflict_message(row, stock_value, new_consumption)
      unit = stock_value.repository_stock_unit_item&.data
      amount = ->(value) { [value.to_d.to_s('F').sub(/\.0\z/, ''), unit].compact.join(' ') }
      "The stock of #{row.repository_row.name} changed since you opened this form: it is now #{amount.call(stock_value.amount)}, " \
        "so consuming #{amount.call(new_consumption)} would make it negative. Neither the amount nor the comment was saved. " \
        'Open Consume again to see the current stock and confirm.'
    end

    def self.install!
      controller = ::MyModuleRepositoriesController
      controller.prepend(StaleDialogGuard) unless controller < StaleDialogGuard
    end
  end
end
