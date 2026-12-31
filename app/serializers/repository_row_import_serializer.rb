# frozen_string_literal: true

class RepositoryRowImportSerializer < ActiveModel::Serializer
  include Rails.application.routes.url_helpers

  attributes :id, :name, :code, :import_status, :import_message

  has_many :repository_cells, serializer: RepositoryCellImportSerializer

  attribute :code do
    object.new_record? ? nil : object.code
  end

  # Things a person should check before importing (fork: ontology names matched by similarity, a name that disagrees with its ID;
  # the add-on's ontology_import.rb sets them). Invalid values stay in import_status / import_message.
  attribute :warnings do
    Array(object.try(:obt_import_warnings))
  end
end
