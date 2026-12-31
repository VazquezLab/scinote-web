# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # A parent -> child link of the current release: relation is_a or part_of (ontology.rb).
  class OntologyEdge < ::ApplicationRecord
    self.table_name = 'obt_ontology_edges'
    self.primary_key = nil
  end
end
