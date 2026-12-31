# frozen_string_literal: true

class RepositoryColumnSerializer < ActiveModel::Serializer
  include Rails.application.routes.url_helpers
  include InputSanitizeHelper

  attributes :message, :name, :data_type, :metadata, :column_items, :add_option_path

  def column_items
    if object.data_type == 'RepositoryListValue'
      curies = option_curies
      object.repository_list_items.map do |item|
        { id: item.id, label: item.data, curie: curies[item.id] }
      end
    elsif object.data_type == 'RepositoryChecklistValue'
      curies = option_curies
      object.repository_checklist_items.map do |item|
        { id: item.id, label: item.data, curie: curies[item.id] }
      end
    elsif object.data_type == 'RepositoryStatusValue'
      object.repository_status_items.map do |item|
        { id: item.id, label: item.data, icon: item.icon }
      end
    end
  end

  # Where the item editors add an option (open lists, ontology terms; fork). nil when the column takes no new options.
  def add_option_path
    return unless object.open || object.ontology.present?

    if object.data_type == 'RepositoryListValue'
      options_repository_repository_columns_list_column_path(object.repository, object)
    elsif object.data_type == 'RepositoryChecklistValue'
      options_repository_repository_columns_checklist_column_path(object.repository, object)
    end
  end

  # { option id => UBERON / CL ID } of an ontology-bound column (fork; add-on ontology.rb). Empty for other columns.
  def option_curies
    return {} unless object.ontology.present? && defined?(OpenbenchTaskLayout::OptionTerm)

    OpenbenchTaskLayout::OptionTerm.map_for(object)
  end

  def message
    if instance_options[:creating]
      I18n.t('libraries.repository_columns.create.success_flash', name: escape_input(object.name))
    elsif instance_options[:editing]
      I18n.t('libraries.repository_columns.update.success_flash', name: escape_input(object.name))
    end
  end
end
