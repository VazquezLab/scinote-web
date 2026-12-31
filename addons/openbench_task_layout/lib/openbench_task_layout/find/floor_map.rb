# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require_relative 'locations'

module OpenbenchTaskLayout
  module ItemSearch
    # The team's floor plans with the markers this user may see. A marker whose location is deleted or unreadable, or whose item is
    # archived or unreadable, is "hidden": not drawn, listed by ID in edit mode, back as soon as the target is.
    class FloorMap
      Equipment = Struct.new(:id, :name, :repository_id, keyword_init: true)

      attr_reader :plans, :markers, :hidden, :locations

      # "read = team storage-location read"
      def self.readable?(team, user)
        ::StorageLocation.storage_locations_enabled? ? team.permission_granted?(user, ::TeamPermissions::STORAGE_LOCATIONS_READ) : false
      end

      # repository_ids: the inventories the user may read (equipment markers).
      def initialize(team, locations, repository_ids)
        @locations = locations
        @plans = FloorPlan.of_team(team).to_a
        all = FloorMarker.where(floor_plan_id: @plans.map(&:id)).order(:id).to_a
        row_ids = all.filter_map(&:repository_row_id)
        @equipment = ::RepositoryRow.active.where(id: row_ids, repository_id: repository_ids).pluck(:id, :name, :repository_id)
                                    .to_h { |id, name, repo| [id, Equipment.new(id: id, name: name, repository_id: repo)] }
        @markers, @hidden = all.partition do |m|
          m.storage_location_id ? @locations.readable?(m.storage_location_id) : @equipment.key?(m.repository_row_id)
        end
        @by_location = @markers.select(&:storage_location_id).index_by(&:storage_location_id)
        @by_row = @markers.select(&:repository_row_id).index_by(&:repository_row_id)
      end

      def equipment(id) = @equipment[id]
      def marker_for_row(id) = @by_row[id]

      # the location's own marker, else its nearest marked ancestor's
      def marker_for_location(id)
        @locations.chain(id).reverse_each do |node|
          return @by_location[node.id] if @by_location[node.id]
        end
        nil
      end

      # marker override, else "[colour]" in the name, else the nearest ancestor's
      def location_colour(id)
        @locations.chain(id).reverse_each do |node|
          colour = @by_location[node.id]&.color || Locations.name_colour(node.name)
          return colour if colour
        end
        nil
      end

      def colour(marker)
        return location_colour(marker.storage_location_id) if marker.storage_location_id

        marker.color || Locations.name_colour(@equipment[marker.repository_row_id]&.name)
      end

      def name(marker)
        return @locations.node(marker.storage_location_id)&.name if marker.storage_location_id

        @equipment[marker.repository_row_id]&.name
      end
    end
  end
end
