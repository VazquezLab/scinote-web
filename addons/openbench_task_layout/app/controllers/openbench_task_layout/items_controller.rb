# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # The item card's "Where used" panel. Read-only on purpose: the record is written by the system only (item_mentions.rb).
  class ItemsController < ::ApplicationController
    def where_used
      item = ::RepositoryRow.find_by(id: params[:id])
      return head :not_found unless item && readable?(item)

      response.headers['Cache-Control'] = 'no-store'
      render json: WhereUsed.new(item, current_user, all: params[:all] == '1').as_json.deep_transform_values { |v| time(v) }
    end

    # The table shown when the pointer rests on an item: ?id=<item id> or ?key=<its base62 code> (mentions). null for any item that is
    # neither a cell line nor a lot of one.
    def vials
      id = params[:key].to_s.match?(/\A[0-9a-zA-Z]{1,10}\z/) ? params[:key].base62_decode : params[:id].to_s[/\A\d{1,18}\z/]
      item = id && ::RepositoryRow.find_by(id: id)
      return head :not_found unless item && readable?(item)

      response.headers['Cache-Control'] = 'no-store'
      # nested=1: the lots of a cell line for its expanded rows in the inventory table (nested_rows.rb)
      summary = params[:nested] == '1' ? NestedRows::LineLots.new(item, current_user) : Vials.new(item, current_user)
      render json: summary.as_json.to_json
    end

    # The "Monitor stock" switch, for every member of the inventory's team.
    def monitoring
      item = ::RepositoryRow.find_by(id: params[:id])
      team = item && ::Repository.find_by(id: item.repository_id)&.team
      return head :not_found unless team && can_read_team?(team)
      return head :unprocessable_content unless [true, false].include?(params[:monitored])

      StockGate.request(self) do
        Monitoring.set!(item, params[:monitored], current_user)
        render json: Monitoring.card(item).transform_values { |v| time(v) }
      end
    end

    # "In use" (in_use.rb): the card's state, and mark / still_using / finished. Anyone who may edit the inventory's items.
    def in_use_card
      item = ::RepositoryRow.find_by(id: params[:id])
      return head :not_found unless item && readable?(item) && item.repository.is_a?(::Repository)

      response.headers['Cache-Control'] = 'no-store'
      render json: InUse.card(item, current_user)
    end

    def in_use
      item = ::RepositoryRow.find_by(id: params[:id])
      repository = item && ::Repository.find_by(id: item.repository_id)
      return head :not_found unless repository.is_a?(::Repository) && readable?(item)
      return head :forbidden unless InUse.permitted?(current_user, item)

      StockGate.request(self) do
        # stock rights for Finished, decided under the gate (stock added while this request waited counts)
        next head(:forbidden) if params[:act] == 'finished' && StockGuards.stock_value_id(item.id) && !InUse.permitted?(current_user, item, stock: true)

        said = case params[:act]
               when 'mark' then InUse.mark!(item, current_user, take_owner: params[:take_owner] == true) && nil
               when 'still_using' then InUse.confirm!(item, current_user, shown: params[:since]) && nil
               when 'take_over' then InUse.take_over!(item, current_user, shown: params[:since], shown_by: params[:by], take_owner: params[:take_owner] == true) && nil
               when 'finished' then InUse.finish!(item, current_user, shown: params[:since], revision: params[:stock_revision])
               else next head(:unprocessable_content)
               end
        render json: { card: InUse.card(item.reload, current_user), message: said, row: table_row(item) }
      end
    end

    # Make aliquots (owner 2026-12-28): containers of this item become aliquots of one size in that size's own row.
    def aliquots
      item = ::RepositoryRow.find_by(id: params[:id])
      return head :not_found unless item && readable?(item) && item.repository.is_a?(::Repository)
      return head :forbidden unless InUse.permitted?(current_user, item, stock: true)

      StockGate.request(self) do
        out = Aliquots.make!(item, current_user, used: params[:used], size_amount: params[:size], size_unit: params[:size_unit], count: params[:count],
                                                 unit_id: params[:unit_id], revision: params[:stock_revision])
        render json: { message: out[:text], row_id: out[:row].id, aliquots: Aliquots.card(::RepositoryRow.find(item.id), current_user) }
      end
    end

    private

    # The inventory table's row, as core's own create answers it, so the open table shows the new In use / Owner / Stock at once.
    def table_row(item)
      repository = item.repository
      ::ActiveModelSerializers::SerializableResource.new(
        item, serializer: ::Lists::RepositoryRowSerializer, scope: current_user, scope_name: :current_user, user: current_user, can_read_repository: true,
              with_reminders: ::Repository.reminders_enabled?, with_stock_management: repository.has_stock_management?,
              can_manage_stock: can_manage_repository_stock?(repository), can_manage_repository_rows: true
      ).as_json
    rescue StandardError => e
      Rails.logger.warn("[obt] in-use: table row of item #{item.id} not built: #{e.class}: #{e.message}")
      nil
    end

    # In the selected team like the card itself, else in the inventory's own or any other team of the person (the card may have been
    # opened from a task of another team, or another tab may have changed the selected team).
    def readable?(item)
      [nil, ::Repository.find_by(id: item.repository_id)&.team, *current_user.teams].uniq.any? do |team|
        next false if team && !can_read_team?(team)

        current_user.permission_team = team if team
        repository = ::Repository.readable_by_user(current_user).find_by(id: item.repository_id)
        repository && can_read_repository?(repository)
      end
    end

    def time(value) = value.respond_to?(:strftime) ? I18n.l(value.in_time_zone, format: :full) : value
  end
end
