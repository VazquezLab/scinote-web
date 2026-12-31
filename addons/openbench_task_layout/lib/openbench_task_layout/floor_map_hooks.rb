# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # The floor plan is the default Locations view once a plan exists (the table stays at ?view=table and inside every location), and
  # the Locations entry of the left menu stays lit on the add-on's find and map pages.
  module FloorMapHooks
    module Index
      def index
        if request.format.html? && params[:parent_id].blank? && params[:view] != 'table' && current_team &&
           ItemSearch::FloorMap.readable?(current_team, current_user) && FloorPlan.of_team(current_team).exists?
          return redirect_to(main_app.obt_map_path)
        end

        super
      end
    end

    module Menu
      def storage_locations_are_selected?
        %w(openbench_task_layout/find openbench_task_layout/floor_map).include?(controller.controller_path) || super
      end
    end

    def self.install!
      ::StorageLocationsController.prepend(Index) unless ::StorageLocationsController < Index
      ::LeftMenuBarHelper.prepend(Menu) unless ::LeftMenuBarHelper < Menu
    end
  end
end
