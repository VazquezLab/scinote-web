# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # "Find an item" (GET /obt/find): search and filters across every inventory of the current team the user may read. Server-rendered,
  # all state in the URL. Matching: lib/openbench_task_layout/find/.
  class FindController < ::ApplicationController
    MAIN_LIMIT = 200
    OTHER_LIMIT = 100

    include ::Rails.application.routes.url_helpers
    helper ::Rails.application.routes.url_helpers
    layout 'fluid'

    before_action :load_team
    before_action { response.headers['Cache-Control'] = 'no-store' }

    def show
      # an HTML page only
      return head :not_acceptable unless request.format.html? || request.format == Mime::ALL

      read_filters
      @locations = ItemSearch::Locations.new(@team, ->(root) { can_read_storage_location?(root) })
      eligible = MentionAdapter.eligible_repository_ids(current_user, @team)
      @all_inventories = ::Repository.where(id: eligible).order(:name, :id).pluck(:id, :name)
      chosen = @inventory_ids.empty? ? eligible : eligible & @inventory_ids
      catalog = ItemSearch::Catalog.new(chosen, @locations)
      @inventory_names = catalog.inventories
      by_id = catalog.items.index_by(&:id)
      @map = load_map(eligible)
      result = ItemSearch::Matcher.search(filtered(catalog.items).map(&:document), @q)
      present(result, by_id)
      render 'openbench_task_layout/find', formats: [:html]
    end

    helper_method :find_url

    private

    def load_team
      @team = current_team
      return render_404 unless @team && can_read_team?(@team)

      current_user.permission_team = @team
    end

    def read_filters
      @q = params[:q].to_s.strip[0, 200]
      @inventory_ids = Array(params[:inventory]).filter_map { |v| Integer(v.to_s, 10, exception: false) }
      @category = params[:category].to_s.presence
      @uncategorised = params[:uncategorised] == '1'
      @location_id = Integer(params[:location].to_s, 10, exception: false)
      @located = params[:located] == '1'
      @in_stock = params[:in_stock] == '1'
      @colour = params[:colour].to_s.presence_in(ItemSearch::Locations::COLOURS)
    end

    def load_map(repository_ids)
      ItemSearch::FloorMap.new(@team, @locations, repository_ids) if ItemSearch::FloorMap.readable?(@team, current_user)
    end

    # the sticker colours of everywhere an item is: its placements and, for marked equipment, its own rectangle
    def colours(item)
      return [] unless @map

      marker = @map.marker_for_row(item.id)
      item.placements.filter_map { |p| @map.location_colour(p.location_id) } + [marker && @map.colour(marker)].compact
    end

    def located?(item) = item.placements.any? || (@map && @map.marker_for_row(item.id))

    def filtered(items)
      items = items.select { |i| i.path.empty? } if @uncategorised
      if @location_id
        inside = @locations.subtree(@location_id)
        items = items.select { |i| i.placements.any? { |p| inside.include?(p.location_id) } }
      end
      items = items.select { |i| located?(i) } if @located && @locations.enabled?
      items = items.select { |i| colours(i).include?(@colour) } if @colour
      items = items.select { |i| i.stock&.amount&.positive? } if @in_stock
      items
    end

    # Category chips count every match (before the category filter, so another chip can be picked); then the filter applies.
    def present(result, by_id)
      main = result.main.map { |d| by_id.fetch(d.id) }
      other = result.other.map { |d| by_id.fetch(d.id) }
      @chips = (main + other).reject { |i| i.path.empty? }.map { |i| i.path.join(' > ') }.tally.sort_by { |path, _| path.downcase }
      if @category
        keep = ->(i) { i.path.join(' > ') == @category }
        main = main.select(&keep)
        other = other.select(&keep)
      end
      @approximate = result.approximate
      @main_total = main.size
      @other_total = other.size
      @main = main.first(MAIN_LIMIT)
      @other = other.first(OTHER_LIMIT)
    end

    # Built from the parsed filters only: a raw request parameter such as script_name would change the URL itself.
    def find_url(changes = {})
      flag = ->(on) { on ? '1' : nil }
      filters = { q: @q, inventory: @inventory_ids, category: @category, uncategorised: flag.(@uncategorised), location: @location_id,
                  located: flag.(@located), in_stock: flag.(@in_stock), colour: @colour }
      main_app.obt_find_path(filters.merge(changes).compact_blank)
    end
  end
end
