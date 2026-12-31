# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # A UBERON or CL term of the current release (read-only vocabulary; ontology.rb loads it).
  class OntologyTerm < ::ApplicationRecord
    self.table_name = 'obt_ontology_terms'
    self.primary_key = 'curie'

    scope :live, -> { where(obsolete: false) }

    def purl = "http://purl.obolibrary.org/obo/#{curie.tr(':', '_')}"
  end
end
