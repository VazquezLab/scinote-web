# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # What the Notes "Insert" menu needs from the server (vendor/build-tiptap/inserts.js): attachments (stored as task results),
  # team sub-templates, inventory values for a lookup table and saved inventory filters. Only for people who may edit this task's
  # Notes; inventory data is limited to what they can read.
  class InsertsController < ::ApplicationController
    MAX_ROWS = 50
    MAX_COLUMNS = 12

    before_action :load_task
    before_action :check_access
    before_action { response.headers['Cache-Control'] = 'no-store' }
    before_action :load_repository, only: %i(items lookup filters)

    # --- attachment: a new result holding the file (so it has SciNote's own permissions, preview, export and reports) -------------
    def attach
      file = params[:file]
      return head :unprocessable_content unless file.respond_to?(:original_filename)
      return render_403 unless can_create_results?(@task)
      return head :content_too_large if file.size > Rails.application.config.x.file_max_size_mb.megabytes

      name = File.basename(file.original_filename.to_s).last(200)
      result = ::Result.transaction do
        result = @task.results.create!(name: name, user: current_user, last_modified_by: current_user)
        raise ActiveRecord::Rollback unless can_manage_result_attachments?(current_user, result)

        asset = result.assets.create!(created_by: current_user, last_modified_by: current_user, team: @task.team,
                                      view_mode: result.assets_view_mode)
        asset.attach_file_version(io: file.tempfile, filename: name)
        asset.post_process_file
        log(:add_result, result, result: result.id)
        log(:result_file_added, result, file: asset.file_name, result: result.id)
        result
      end
      return render_403 unless result

      render json: { name: name, url: main_app.my_module_results_path(@task, result_id: result.id) }
    end

    # --- sub-templates -----------------------------------------------------------------------------------------------------------
    def templates
      rows = NoteTemplate.where(team_id: @task.team.id).order(:name, :id)
      render json: { templates: rows.map { |t| { id: t.id, name: t.name, markdown: t.markdown, mine: t.created_by_id == current_user.id } } }
    end

    def create_template
      template = NoteTemplate.new(team_id: @task.team.id, name: params[:name].to_s.strip, markdown: params[:markdown].to_s,
                                  created_by_id: current_user.id, created_at: Time.current)
      return render(json: { error: template.errors.full_messages.to_sentence }, status: :unprocessable_content) unless template.save

      render json: { id: template.id }
    end

    def destroy_template
      template = NoteTemplate.find_by(id: params[:template_id], team_id: @task.team.id, created_by_id: current_user.id)
      return head :not_found unless template

      template.destroy!
      head :no_content
    end

    # --- inventory: lookup table (a snapshot) and saved filters ------------------------------------------------------------------
    def inventories
      list = ::Repository.readable_by_user(current_user).active.order(:name)
      render json: { inventories: list.map { |r| { id: r.id, name: r.name } } }
    end

    def items
      rows = @repository.repository_rows.active
      query = params[:q].to_s.strip.first(100)
      rows = rows.where('repository_rows.name ILIKE ?', "%#{::ActiveRecord::Base.sanitize_sql_like(query)}%") if query.present?
      render json: { columns: @repository.repository_columns.order(:id).map { |c| { id: c.id, name: c.name } },
                     items: rows.order(:name, :id).limit(MAX_ROWS).map { |r| { id: r.id, name: r.name, code: r.code } } }
    end

    def lookup
      ids = Array(params[:item_ids]).first(MAX_ROWS)
      columns = @repository.repository_columns.where(id: Array(params[:column_ids]).first(MAX_COLUMNS)).order(:id).to_a
      rows = @repository.repository_rows.active.where(id: ids).order(:name, :id)
                        .preload(repository_cells: :value)
      render json: {
        inventory: @repository.name, by: current_user.full_name, date: Time.zone.today.iso8601,
        header: %w(Item ID) + columns.map(&:name),
        rows: rows.map do |row|
          cells = row.repository_cells.index_by(&:repository_column_id)
          [row.name, row.code] + columns.map { |c| cells[c.id]&.value&.formatted.to_s }
        end
      }
    end

    def filters
      render json: { filters: @repository.repository_table_filters.order(:name).map { |f| { id: f.id, name: f.name } } }
    end

    private

    def load_task
      @task = ::MyModule.find_by(id: params[:id])
      head :not_found unless @task
    end

    def check_access
      return render_403 unless can_read_team?(@task.team) # membership first (team-independent)

      current_user.permission_team = @task.team
      render_403 unless can_update_my_module_description?(@task)
    end

    def load_repository
      @repository = ::Repository.readable_by_user(current_user).active.find_by(id: params[:repository_id])
      head :not_found unless @repository
    end

    def log(type, result, message_items)
      ::Activities::CreateActivityService.call(activity_type: type, owner: current_user, team: @task.team, subject: result,
                                               project: @task.experiment.project, message_items: message_items)
    end
  end
end
