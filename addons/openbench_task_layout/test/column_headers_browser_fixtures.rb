# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Synthetic inventory for column_headers_browser_check.js: long column names, descriptions, a wrapped list and text column and an
# unwrapped one, rows with long values. Run through .trial/bin/guards-browser.sh (disposable copy only). Writes sign-in and ids to
# tmp/obt-column-headers.json (mode 0600).
load File.expand_path('inventory_helpers.rb', __dir__)
inv = inventory
repo = inv.repo
mk = lambda do |name, type, **meta|
  RepositoryColumn.create!(repository: repo, name: name, data_type: type, created_by: U, metadata: meta.transform_keys(&:to_s))
end
long = mk.('Bacterial_Resistance_Marker_For_Selection', 'RepositoryTextValue', description: 'Antibiotic the plasmid resists (for plates). [bad](javascript:alert(1)) <img src=x onerror=alert(2)>')
species = mk.('Species', 'RepositoryListValue', delimiter: 'auto', description: 'Species as identified in the field. Taxonomy: [NCBI Taxonomy](https://www.ncbi.nlm.nih.gov/taxonomy), checked 2026-12-30.', wrap: true)
wraptext = mk.('Wrapped_Notes', 'RepositoryTextValue', wrap: true)
plain = mk.('Plain_Notes', 'RepositoryTextValue')
wide = mk.('Wide_Notes', 'RepositoryTextValue', width: 400)
later = mk.('Later_Notes', 'RepositoryTextValue')
binomial = 'Myotis lucifugus lucifugus (little brown bat, a long synthetic label for wrapping)'
item_long = RepositoryListItem.create!(repository_column: species, data: binomial, created_by: U, last_modified_by: U)
text = 'A long synthetic note that should wrap onto several lines when the column asks for it, and stay on one line otherwise.'
cell = lambda do |row, column, klass, attrs|
  klass.create!(attrs.merge(created_by: U, last_modified_by: U, repository_cell_attributes: { repository_row: row, repository_column: column }))
end
rows = Array.new(3) { |i| item(inv, 1, name: "QA header row #{i + 1}") }
rows.each do |row|
  cell.(row, species, RepositoryListValue, repository_list_item: item_long)
  cell.(row, wraptext, RepositoryTextValue, data: text)
  cell.(row, plain, RepositoryTextValue, data: text)
  cell.(row, wide, RepositoryTextValue, data: text)
  cell.(row, later, RepositoryTextValue, data: text)
  cell.(row, long, RepositoryTextValue, data: 'Ampicillin')
end
File.write(Rails.root.join('tmp/obt-column-headers.json'),
           { email: U.email, password: PASSWORD, repo: repo.id, long: long.id, species: species.id, wraptext: wraptext.id, plain: plain.id, wide: wide.id, later: later.id }.to_json,
           perm: 0o600)
puts 'fixtures ready'
