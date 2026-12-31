# frozen_string_literal: true

module RepositoryColumns
  class ListColumnsController < RepositoryColumnsController
    helper_method :delimiters
    # own name: re-declaring the parent's :load_column would replace its options (update/destroy/items would lose the column)
    before_action :load_option_column, only: :add_option
    before_action :check_add_option_permissions, only: :add_option

    def create
      service = RepositoryColumns::CreateColumnService
                .call(user: current_user, repository: @repository, team: current_team,
                      column_type: Extends::REPOSITORY_DATA_TYPES[:RepositoryListValue],
                      params: repository_column_params)

      if service.succeed?
        render json: service.column, status: :created, creating: true
      else
        render json: service.errors, status: :unprocessable_entity
      end
    end

    def update
      service = RepositoryColumns::UpdateListColumnService
                .call(user: current_user,
                      team: current_team,
                      column: @repository_column,
                      params: repository_column_update_params)

      if service.succeed?
        render json: service.column, status: :ok, editing: true
      else
        render json: service.errors, status: :unprocessable_entity
      end
    end

    def items
      column_list_items = if params[:all_options]
                            @repository_column.repository_list_items.select(:id, :data)
                          else
                            @repository_column.repository_list_items
                                              .where('data ILIKE ?', "%#{search_params[:query]}%")
                                              .order(data: :asc)
                                              .select(:id, :data)
                          end

      render json: column_list_items.map { |i| { value: i.id, label: escape_input(i.data) } }, status: :ok
    end

    # Open list (fork, owner 2026-12-30): anyone who may edit the inventory's items may add a new option by typing it (e.g. a new species,
    # or "<Genus> spc."). Squished, matched case-insensitively against the existing options (an existing one is returned instead of a
    # duplicate), at most REPOSITORY_LIST_ITEMS_PER_COLUMN options. Not shown in the activity feed (owner); the option keeps created_by/at.
    def add_option
      text = params[:data].to_s.squish
      return render json: { error: t('repositories.list_options.blank') }, status: :unprocessable_entity if text.blank?
      if text.length > Constants::TEXT_MAX_LENGTH
        return render json: { error: t('repositories.list_options.too_long') }, status: :unprocessable_entity
      end

      result = nil
      ActiveRecord::Base.transaction do
        @repository_column.lock!
        items = @repository_column.repository_list_items.to_a
        existing = items.detect { |i| i.data.to_s.squish.casecmp?(text) }
        if existing
          result = [existing, false]
        elsif items.size >= Constants::REPOSITORY_LIST_ITEMS_PER_COLUMN
          result = :full
        else
          item = RepositoryListItem.create!(repository_column: @repository_column, data: text,
                                            created_by: current_user, last_modified_by: current_user)
          result = [item, true]
        end
      end
      if result == :full
        return render json: { error: t('repositories.list_options.full', count: Constants::REPOSITORY_LIST_ITEMS_PER_COLUMN) },
                      status: :unprocessable_entity
      end

      item, created = result
      render json: { value: item.id, label: item.data, created: created }, status: created ? :created : :ok
    end

    private

    def load_option_column
      load_column
    end

    def check_add_option_permissions
      allowed = @repository.is_a?(Repository) && @repository_column.repository_list_value? && @repository_column.open &&
                can_manage_repository_rows?(@repository)
      render_403 unless allowed
    end

    def search_params
      params.permit(:query, :repository_id, :id)
    end

    def repository_column_params
      params
        .require(:repository_column)
        .permit(:name, :description, :wrap, :width, metadata: [:delimiter], repository_list_items_attributes: %i(data))
    end

    def repository_column_update_params
      params
        .require(:repository_column)
        .permit(:name, :description, :wrap, :width, repository_list_items_attributes: %i(data))
    end

    def delimiters
      Constants::REPOSITORY_LIST_ITEMS_DELIMITERS
        .split(',')
        .map { |e| Hash[t('libraries.manange_modal_column.list_type.delimiters.' + e), e] }
        .inject(:merge)
    end
  end
end
