# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Synthetic inventory for ontology_ui_browser_check.js (plan .trial/plans/ontology-menus/plan-v4.md, UI side): a grouped single-select
# Tissue column bound to the anatomy scope, a grouped multi-select (checklist) Cell type column bound to the cell scope, a plain list
# (control), two rows. The `ontology` setting is written straight into the column metadata (the backend validation may not exist yet);
# the CURIEs, the ontology endpoints and add_option are stubbed by the browser check. Run through .trial/bin/guards-browser.sh.
# Writes sign-in and ids to tmp/obt-ontology-ui.json (mode 0600).
load File.expand_path('inventory_helpers.rb', __dir__)
inv = inventory
repo = inv.repo
tissue = RepositoryColumn.new(repository: repo, name: 'Tissue', data_type: 'RepositoryListValue', created_by: U, metadata: { 'delimiter' => 'auto' })
['heart', 'lung', 'trachea', 'kidney', 'tumor'].each { |o| tissue.repository_list_items.build(data: o, created_by: U, last_modified_by: U) }
tissue.save!
cell = RepositoryColumn.new(repository: repo, name: 'Cell type', data_type: 'RepositoryChecklistValue', created_by: U, metadata: { 'delimiter' => 'auto' })
['fibroblast', 'fibroblast-like', 'epithelial cell'].each { |o| cell.repository_checklist_items.build(data: o, created_by: U, last_modified_by: U) }
cell.save!
plain = RepositoryColumn.new(repository: repo, name: 'Plain list', data_type: 'RepositoryListValue', created_by: U, metadata: { 'delimiter' => 'auto' })
%w(Alpha Beta).each { |o| plain.repository_list_items.build(data: o, created_by: U, last_modified_by: U) }
plain.save!
# tree + ontology binding written as plain metadata (UI test; the backend validates these in its own checks)
tissue_tree = [{ 'label' => 'Cardiovascular', 'items' => ['heart'] }, { 'label' => 'Respiratory', 'items' => %w(lung) }]
tissue.update_column(:metadata, tissue.metadata.merge('tree' => tissue_tree, 'ontology' => { 'scope' => 'anatomy' }))
cell_tree = [{ 'label' => 'Common in the lab', 'items' => %w(fibroblast fibroblast-like) }]
cell.update_column(:metadata, cell.metadata.merge('tree' => cell_tree, 'ontology' => { 'scope' => 'cell' }))
rows = Array.new(2) { |i| item(inv, 1, name: "QA onto row #{i + 1}") }
ids = ->(col, items) { items.to_h { |i| [i.data, i.id] } }
File.write(Rails.root.join('tmp/obt-ontology-ui.json'),
           { email: U.email, password: PASSWORD, repo: repo.id, rows: rows.map(&:id), tissue: tissue.id, cell: cell.id, plain: plain.id,
             tissue_items: ids.call(tissue, tissue.repository_list_items), cell_items: ids.call(cell, cell.repository_checklist_items) }.to_json,
           perm: 0o600)
puts 'fixtures ready'
