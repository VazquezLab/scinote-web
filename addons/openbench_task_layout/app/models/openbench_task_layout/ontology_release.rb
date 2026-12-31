# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # One loaded release of the UBERON + CL composite (ontology.rb). Only one is current.
  class OntologyRelease < ::ApplicationRecord
    self.table_name = 'obt_ontology_releases'

    def self.current = find_by(current: true)
  end
end
