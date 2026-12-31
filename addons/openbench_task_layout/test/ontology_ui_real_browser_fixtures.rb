# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Synthetic inventory for ontology_ui_real_browser_check.js: the UI against the REAL backend (no stubs). Loads the synthetic ontology
# (fixtures/ontology_mini.obo, as the backend's ontology_*_check.rb do) and binds the columns with the backend's own helper:
# a grouped single-select Tissue column (anatomy; heart, lung mapped, "kidney" and "tumor" lab terms), a grouped multi-select Cell type
# column (cell; fibroblast mapped, "fibroblast-like" lab term), a plain list (control), two rows. Run through .trial/bin/guards-browser.sh.
# Writes sign-in, ids and column names to tmp/obt-ontology-ui-real.json (mode 0600).
load File.expand_path('ontology_helpers.rb', __dir__)
load_fixture!
inv = inventory
tissue = bound_col(inv, 'anatomy', %w(heart lung kidney tumor))
tissue.tree = [{ 'label' => 'Cardiovascular', 'items' => ['heart'] }, { 'label' => 'Respiratory', 'items' => ['lung'] }]
tissue.save!
cell = bound_col(inv, 'cell', %w(fibroblast fibroblast-like), type: 'RepositoryChecklistValue')
cell.tree = [{ 'label' => 'Common in the lab', 'items' => %w(fibroblast fibroblast-like) }]
cell.save!
{ 'heart' => 'UBERON:0000948', 'lung' => 'UBERON:0002048' }.each { |l, c| map!(items_of(tissue).find { |o| o.data == l }, c) }
map!(items_of(cell).find { |o| o.data == 'fibroblast' }, 'CL:0000057')
plain = RepositoryColumn.new(repository: inv.repo, name: 'Plain list', data_type: 'RepositoryListValue', created_by: U, metadata: { 'delimiter' => 'auto' })
%w(Alpha Beta).each { |o| plain.repository_list_items.build(data: o, created_by: U, last_modified_by: U) }
plain.save!
rows = Array.new(2) { |i| item(inv, 1, name: "QA onto row #{i + 1}") }
ids = ->(col) { items_of(col).to_h { |i| [i.data, i.id] } }
File.write(Rails.root.join('tmp/obt-ontology-ui-real.json'),
           { email: U.email, password: PASSWORD, repo: inv.repo.id, rows: rows.map(&:id), tissue: tissue.id, cell: cell.id, plain: plain.id,
             tissue_name: tissue.name, cell_name: cell.name, tissue_items: ids.call(tissue), cell_items: ids.call(cell) }.to_json, perm: 0o600)
puts 'fixtures ready'
