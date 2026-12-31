# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # The floor plan (GET /obt/map): uploaded room pictures with rectangles for storage locations, boxes and equipment. Reading needs the
  # team's storage-location read permission; changing anything needs its storage-location create permission. Server-rendered; the only
  # script (floor-map.js) turns a drag on the picture into the numbers of the "add a rectangle" form.
  class FloorMapController < ::ApplicationController
    PANEL_ITEMS = 50
    EQUIPMENT_SUGGESTIONS = 1000
    MAX_PLANS = 30

    include ::Rails.application.routes.url_helpers
    helper ::Rails.application.routes.url_helpers
    layout 'fluid'

    before_action :load_team
    before_action :check_write, only: %i(create_plan update_plan destroy_plan create_marker update_marker destroy_marker)
    before_action { response.headers['Cache-Control'] = 'no-store' unless action_name == 'image' }

    def show
      return head :not_acceptable unless request.format.html? || request.format == Mime::ALL

      load_map
      @can_edit = can_create_storage_locations?(@team)
      @edit = @can_edit && params[:edit] == '1'
      select_target
      @plan ||= @map.plans.find { |p| p.id == id_param(:plan) } || @map.plans.first
      load_editor if @edit
      render 'openbench_task_layout/floor_map', formats: [:html]
    end

    def image
      plan = find_plan
      return head :not_found unless plan&.image&.attached?

      response.headers['X-Content-Type-Options'] = 'nosniff'
      response.headers['Cache-Control'] = 'private, max-age=300'
      send_data plan.image.download, type: plan.image.content_type, disposition: 'inline', filename: "floor-plan-#{plan.id}"
    end

    def create_plan
      return back('There are already too many floor plans') if FloorPlan.of_team(@team).count >= MAX_PLANS

      upload, type = checked_picture
      return back(@picture_error || 'Choose a picture of the room') unless upload

      plan = FloorPlan.new(team_id: @team.id, name: params[:name].to_s.squish, created_by_id: current_user.id,
                           position: (FloorPlan.of_team(@team).maximum(:position) || 0) + 1)
      return back(plan.errors.full_messages.to_sentence) unless plan.valid?

      FloorPlan.transaction do
        plan.save!
        attach(plan, upload, type)
      end
      redirect_to main_app.obt_map_path(plan: plan.id, edit: 1)
    end

    # rename and / or replace the picture (the rectangles stay: they are fractions of the picture)
    def update_plan
      plan = find_plan
      return render_404 unless plan

      upload, type = checked_picture
      return back(@picture_error, plan) if @picture_error

      plan.name = params[:name].to_s.squish if params[:name].present?
      return back(plan.errors.full_messages.to_sentence, plan) unless plan.valid?

      FloorPlan.transaction do
        plan.save!
        attach(plan, upload, type) if upload
      end
      redirect_to main_app.obt_map_path(plan: plan.id, edit: 1)
    end

    def destroy_plan
      plan = find_plan
      return render_404 unless plan

      plan.destroy!
      redirect_to main_app.obt_map_path(edit: 1)
    end

    def create_marker
      plan = FloorPlan.of_team(@team).find_by(id: id_param(:plan))
      return render_404 unless plan

      target = params[:equipment].present? ? equipment_target : location_target
      return back(target[:error], plan) if target[:error]

      marker = plan.markers.new(target.merge(geometry, color: params[:color].presence))
      return back(marker.errors.full_messages.to_sentence, plan) unless marker.save

      redirect_to main_app.obt_map_path(plan: plan.id, edit: 1)
    rescue ActiveRecord::RecordNotUnique
      back('That is already marked on a floor plan', plan)
    end

    def update_marker
      marker = find_marker
      return render_404 unless marker

      marker.color = params[:color].presence
      return back(marker.errors.full_messages.to_sentence, marker.floor_plan) unless marker.save

      redirect_to main_app.obt_map_path(plan: marker.floor_plan_id, edit: 1)
    end

    def destroy_marker
      marker = find_marker
      return render_404 unless marker

      marker.destroy!
      redirect_to main_app.obt_map_path(plan: marker.floor_plan_id, edit: 1)
    end

    private

    def load_team
      @team = current_team
      return render_404 unless @team && ::StorageLocation.storage_locations_enabled?
      return render_403 unless can_read_team?(@team) && ItemSearch::FloorMap.readable?(@team, current_user)

      current_user.permission_team = @team
    end

    def check_write
      render_403 unless can_create_storage_locations?(@team)
    end

    def id_param(name) = Integer(params[name].to_s, 10, exception: false)

    def find_plan = FloorPlan.of_team(@team).find_by(id: id_param(:id))

    def find_marker
      FloorMarker.joins(:floor_plan).where(obt_floor_plans: { team_id: @team.id }).find_by(id: id_param(:id))
    end

    def back(message, plan = nil)
      flash[:error] = message
      redirect_to main_app.obt_map_path(plan: plan&.id, edit: 1)
    end

    def repository_ids
      @repository_ids ||= MentionAdapter.eligible_repository_ids(current_user, @team)
    end

    def locations
      @locations ||= ItemSearch::Locations.new(@team, ->(root) { can_read_storage_location?(root) })
    end

    def load_map
      @map = ItemSearch::FloorMap.new(@team, locations, repository_ids)
    end

    # ?location_id= / ?row_id= (from Find) and ?marker= (a click): which plan to show, what to highlight, what the panel describes
    def select_target
      if (id = id_param(:location_id)) && locations.readable?(id)
        @selected_location = id
        @highlight = @map.marker_for_location(id)
      elsif (id = id_param(:row_id)) && (@highlight = @map.marker_for_row(id))
        @selected_row = id
      elsif (id = id_param(:marker)) && (@highlight = @map.markers.find { |m| m.id == id })
        @selected_location = @highlight.storage_location_id
        @selected_row = @highlight.repository_row_id
      end
      @plan = @map.plans.find { |p| p.id == @highlight.floor_plan_id } if @highlight
      load_panel if @selected_location
    end

    def load_panel
      inside = locations.subtree(@selected_location)
      @sub_locations = inside.map { |id| locations.node(id) }.select { |n| n.parent_id == @selected_location }
                             .sort_by { |n| [n.name.to_s.downcase, n.id] }
      scope = ::StorageLocationRepositoryRow.where(storage_location_id: inside.to_a)
                                            .joins(:repository_row)
                                            .where(repository_rows: { archived: false, repository_id: repository_ids })
      @panel_total = scope.distinct.count(:repository_row_id)
      ids = scope.distinct.order(:repository_row_id).limit(PANEL_ITEMS).pluck(:repository_row_id)
      @panel_items = ::RepositoryRow.where(id: ids).order(:name, :id).to_a
    end

    def load_editor
      @location_options = locations.options.select { |_, id| locations.node(id).team_id == @team.id }
      inventories = ::Repository.where(id: repository_ids, team_id: @team.id)
                                .where("repositories.name ~* 'equipment|instrument'")
      @equipment_options = ::RepositoryRow.active.where(repository_id: inventories.select(:id))
                                          .order(:name).limit(EQUIPMENT_SUGGESTIONS).pluck(:id, :name)
    end

    # only a location of this team that the user may read
    def location_target
      id = id_param(:location)
      return { error: 'Choose a storage location or type an equipment item ID' } unless id && locations.readable?(id) &&
                                                                                      locations.node(id).team_id == @team.id

      { storage_location_id: id }
    end

    # "IT123": an active item of an inventory of this team that the user may read
    def equipment_target
      id = params[:equipment].to_s.strip[/\A(?:IT)?(\d{1,18})\b/i, 1]
      row = id && ::RepositoryRow.active.joins(:repository).where(repositories: { team_id: @team.id, archived: false })
                                 .find_by(id: id.to_i, repository_id: repository_ids)
      row ? { repository_row_id: row.id } : { error: 'No such equipment item (use its ID, for example IT123)' }
    end

    # percentages from the form -> fractions of the picture
    def geometry
      %i(x y w h).to_h { |k| [k, (Float(params[k].to_s, exception: false) || -1) / 100.0] }
    end

    # [upload, content type], or nil (with @picture_error if a file was sent but refused); SVG and other types are refused.
    def checked_picture
      file = params[:image]
      return nil unless file.is_a?(ActionDispatch::Http::UploadedFile)

      return refuse_picture("The picture is too large (at most #{NoteImages::MAX_BYTES / 1024 / 1024} MB)") if file.size > NoteImages::MAX_BYTES

      type = NoteImages.detect(file.tempfile)
      return refuse_picture('Only PNG, JPEG or WebP pictures can be used') unless file.size.positive? && NoteImages::TYPES.key?(type)
      return refuse_picture('The server is busy processing another picture; try again in a moment') unless NoteImages::SLOT.try_lock

      begin
        NoteImages.inspect!(file.path, type)
      ensure
        NoteImages::SLOT.unlock
      end
      [file, type]
    rescue NoteImages::Refused => e
      refuse_picture(e.message)
    end

    def refuse_picture(message)
      @picture_error = message
      nil
    end

    def attach(plan, file, type)
      file.tempfile.rewind
      plan.image.attach(io: file.tempfile, filename: "floor-plan.#{NoteImages::TYPES.fetch(type).first}", content_type: type, identify: false)
    end
  end
end
