# frozen_string_literal: true

# Adding an option while editing an item (fork): open lists (owner 2026-12-30: anyone who may edit the inventory's items may add a value,
# e.g. a new species or "<Genus> spc.") and ontology-bound columns (owner 2026-12-31: choosing a UBERON / CL term that is not yet an
# option adds it with its ID). Single- and multi-select lists. Params: `data` (a typed label, open columns) or `curie` (an ontology term,
# ontology-bound columns; its label comes from the ontology). The column is locked; an existing option is returned instead of a duplicate
# (labels compared squished, case-insensitively; terms by ID). Not shown in the activity feed (owner); the option keeps created_by/at.
# Response: { id, value, label, curie, created } (value = id, for the older clients).
module ColumnOptionAdding
  extend ActiveSupport::Concern

  included do
    before_action :load_option_column, only: :add_option
    before_action :check_add_option_permissions, only: :add_option
  end

  def add_option
    ontology = defined?(OpenbenchTaskLayout::Ontology) ? OpenbenchTaskLayout::Ontology : nil
    curie = params[:curie].present? ? ontology&.normalize(params[:curie]) : nil
    return render json: { error: t('repositories.list_options.unknown_term') }, status: :unprocessable_entity if params[:curie].present? && !curie

    result = curie ? add_term_option(ontology, curie) : add_text_option
    return render json: { error: result[:error] }, status: :unprocessable_entity if result[:error]

    item, created, item_curie = result.values_at(:item, :created, :curie)
    render json: { id: item.id, value: item.id, label: item.data, curie: item_curie, created: created }, status: created ? :created : :ok
  end

  private

  def option_klass
    @repository_column.repository_checklist_value? ? RepositoryChecklistItem : RepositoryListItem
  end

  def option_cap
    if @repository_column.repository_checklist_value?
      Constants::REPOSITORY_CHECKLIST_ITEMS_PER_COLUMN
    else
      Constants::REPOSITORY_LIST_ITEMS_PER_COLUMN
    end
  end

  def add_term_option(ontology, curie)
    term = ontology.resolve(curie)
    return { error: t('repositories.list_options.unknown_term') } unless term && ontology.in_scope?(term, ontology.scope_of(@repository_column))

    ActiveRecord::Base.transaction do
      @repository_column.lock!
      item, created = ontology.option_for!(@repository_column, term, current_user)
      { item: item, created: created, curie: term.curie }
    end
  rescue ArgumentError
    { error: t('repositories.list_options.full', count: option_cap) }
  end

  def add_text_option
    return { error: t('repositories.list_options.not_open') } unless @repository_column.open

    text = params[:data].to_s.squish
    return { error: t('repositories.list_options.blank') } if text.blank?
    max = @repository_column.repository_checklist_value? ? Constants::NAME_MAX_LENGTH : Constants::TEXT_MAX_LENGTH
    return { error: t('repositories.list_options.too_long') } if text.length > max

    ActiveRecord::Base.transaction do
      @repository_column.lock!
      items = option_klass.where(repository_column_id: @repository_column.id).to_a
      existing = items.detect { |i| i.data.to_s.squish.casecmp?(text) }
      if existing
        { item: existing, created: false, curie: option_curie(existing) }
      elsif items.size >= option_cap
        { error: t('repositories.list_options.full', count: option_cap) }
      else
        item = option_klass.create!(repository_column: @repository_column, data: text,
                                    created_by: current_user, last_modified_by: current_user)
        { item: item, created: true, curie: nil }
      end
    end
  end

  def option_curie(item)
    return nil unless defined?(OpenbenchTaskLayout::OptionTerm)

    OpenbenchTaskLayout::OptionTerm.find_by(option_type: item.class.name, option_id: item.id)&.curie
  end

  # own name: re-declaring the parent's :load_column would replace its options (update/destroy/items would lose the column)
  def load_option_column
    load_column
  end

  def check_add_option_permissions
    kind_ok = @repository_column.repository_list_value? || @repository_column.repository_checklist_value?
    mode_ok = @repository_column.open || @repository_column.ontology.present?
    allowed = @repository.is_a?(Repository) && kind_ok && mode_ok && can_manage_repository_rows?(@repository)
    render_403 unless allowed
  end
end
