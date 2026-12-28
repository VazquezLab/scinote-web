# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require_relative 'stock_guards'

module OpenbenchTaskLayout
  # The Consume dialog on a task's Assigned Items (web). The dialog's save URL carries the stock revision it was opened with; a save
  # against a newer stock is refused (409, nothing saved) and the page shows why. Core's own "Out of stock!" warning is unchanged.
  # Everything else about stale stock: stock_guards.rb.
  #
  # CHECK ON EVERY SCINOTE UPGRADE: core MyModuleRepositoriesController#consume_modal renders consume_modal.json.jbuilder, whose
  # `update_url` the Vue dialog posts to verbatim; #update_consumption below is core's action with the revision passed on.
  module StockConsumption
    module ConsumeDialog
      def consume_modal
        # Read before core reads what it shows: a change in between makes the dialog outdated, never wrong.
        row_id = @repository.repository_rows.where(id: params[:row_id]).pick(:id)
        revision = StockGuards.revision(StockGuards.stock_value_id(row_id))
        super
        return unless response.status == 200

        body = JSON.parse(response.body)
        body['update_url'] = StockGuards.with_revision(body['update_url'], revision)
        self.response_body = body.to_json
      end

      def update_consumption
        StockGate.request(self) do
          row = @my_module.my_module_repository_rows.find_by(id: params[:module_row_id])
          raise StockGate::StaleStock, 'This item is no longer assigned to the task. Nothing was saved.' unless row && row.repository_row.repository_id == @repository.id

          before = row.stock_consumption
          row.consume_stock(current_user, params[:stock_consumption], params[:comment], revision: params[:obt_stock_revision],
                                                                                              places: ItemUses.places_param(params[:places]))
          log_activity(row, before, row.comment)
          protocol_consumption_notification(params[:comment], row)
          render json: {}, status: :ok
        rescue StockGate::Question => e
          # The page asks where the containers are now and posts to the same address again.
          e.extra[:obt_return].merge!(url: request.fullpath, total: params[:stock_consumption].to_s, comment: params[:comment].to_s)
          raise
        end
      end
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

    def self.install!
      controller = ::MyModuleRepositoriesController
      controller.prepend(ConsumeDialog) unless controller < ConsumeDialog
    end
  end
end
