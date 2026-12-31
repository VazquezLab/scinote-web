# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Ontology-backed tissue / cell-type values (ontology.rb; plan .trial/plans/ontology-menus/plan-v4.md, owner 2026-12-31): a read-only
# copy of one pinned UBERON + CL release (terms, is_a / part_of edges) and the CURIE of every option of an ontology-bound column.
class CreateObtOntology < ActiveRecord::Migration[8.1]
  def change
    create_table :obt_ontology_releases do |t|
      t.string :source_url, null: false
      t.string :version, null: false          # e.g. 2026-11-05 (owl:versionInfo / data-version)
      t.string :sha256, null: false
      t.integer :terms_count, null: false, default: 0
      t.integer :edges_count, null: false, default: 0
      t.boolean :current, null: false, default: false
      t.timestamps
    end

    create_table :obt_ontology_terms, id: false do |t|
      t.string :curie, null: false, primary_key: true # UBERON:0002107, CL:0000057
      t.string :prefix, null: false
      t.string :label, null: false
      t.text :definition
      t.jsonb :synonyms, null: false, default: []     # exact and related synonyms (labels only)
      t.jsonb :alt_ids, null: false, default: []
      t.boolean :obsolete, null: false, default: false
      t.string :replaced_by
      t.bigint :release_id, null: false
    end
    add_index :obt_ontology_terms, :prefix
    add_index :obt_ontology_terms, 'LOWER(label)', name: 'index_obt_ontology_terms_on_lower_label'
    add_index :obt_ontology_terms, :label, using: :gin, opclass: :gin_trgm_ops, name: 'index_obt_ontology_terms_on_label_trgm'
    add_index :obt_ontology_terms, :alt_ids, using: :gin

    create_table :obt_ontology_edges, id: false do |t|
      t.string :child, null: false
      t.string :parent, null: false
      t.string :relation, null: false # is_a | part_of
    end
    add_index :obt_ontology_edges, %i(child parent relation), unique: true, name: 'index_obt_ontology_edges_unique'
    add_index :obt_ontology_edges, %i(parent relation)

    create_table :obt_option_terms do |t|
      t.string :option_type, null: false # RepositoryListItem | RepositoryChecklistItem
      t.bigint :option_id, null: false
      t.string :curie, null: false
      t.timestamps
    end
    add_index :obt_option_terms, %i(option_type option_id), unique: true
    add_index :obt_option_terms, :curie
  end
end
