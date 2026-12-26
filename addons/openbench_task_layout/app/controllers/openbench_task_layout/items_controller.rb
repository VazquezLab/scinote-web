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
      render json: Vials.new(item, current_user).as_json.to_json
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

    private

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
