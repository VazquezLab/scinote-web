# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # The UBERON / CL ID (CURIE) of one option of an ontology-bound list or checklist column: the stable key behind the simple label
  # shown to people. Lab terms (not in the ontology) have no row.
  class OptionTerm < ::ApplicationRecord
    self.table_name = 'obt_option_terms'
    TYPES = %w(RepositoryListItem RepositoryChecklistItem).freeze

    validates :option_type, inclusion: { in: TYPES }
    validates :option_id, :curie, presence: true

    def self.for(option) = find_by(option_type: option.class.name, option_id: option.id)

    # { option_id => curie } for the options of one column.
    def self.map_for(column)
      klass = column.repository_checklist_value? ? 'RepositoryChecklistItem' : 'RepositoryListItem'
      ids = column.items.pluck(:id)
      where(option_type: klass, option_id: ids).pluck(:option_id, :curie).to_h
    end
  end
end
