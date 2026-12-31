# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Synthetic inventory for nested_lists_browser_check.js: a grouped list column (Tissue, with a tree and one option left out of it), an
# open list column (Species) and a plain list column (control), two rows. Run through .trial/bin/guards-browser.sh (disposable copy).
# Writes sign-in and ids to tmp/obt-nested-lists.json (mode 0600).
load File.expand_path('inventory_helpers.rb', __dir__)
inv = inventory
repo = inv.repo
tissue = RepositoryColumn.new(repository: repo, name: 'Tissue', data_type: 'RepositoryListValue', created_by: U, metadata: { 'delimiter' => 'auto' })
%w(lung trachea heart plagiopatagium kidney).each { |o| tissue.repository_list_items.build(data: o, created_by: U, last_modified_by: U) }
tissue.repository_list_items.build(data: 'skin of body', created_by: U, last_modified_by: U)
tissue.tree = [{ 'label' => 'Integument', 'items' => ['skin of body', 'plagiopatagium'] },
               { 'label' => 'Respiratory', 'items' => ['lung'], 'groups' => [{ 'label' => 'Upper airway', 'items' => ['trachea'] }] },
               { 'label' => 'Cardiovascular', 'items' => ['heart'] }] # "kidney" is left out on purpose: it must appear under "Other"
tissue.save!
species = RepositoryColumn.new(repository: repo, name: 'Species', data_type: 'RepositoryListValue', created_by: U, metadata: { 'delimiter' => 'auto', 'open' => true })
['Myotis lucifugus', 'Myotis yumanensis', 'Eptesicus fuscus', 'Myotis septentrionalis', 'Myotis sodalis', 'Myotis grisescens', 'Lasiurus borealis'].each do |o|
  species.repository_list_items.build(data: o, created_by: U, last_modified_by: U)
end
species.save!
plain = RepositoryColumn.new(repository: repo, name: 'Plain list', data_type: 'RepositoryListValue', created_by: U, metadata: { 'delimiter' => 'auto' })
%w(Alpha Beta).each { |o| plain.repository_list_items.build(data: o, created_by: U, last_modified_by: U) }
plain.save!
rows = Array.new(2) { |i| item(inv, 1, name: "QA nested row #{i + 1}") }
File.write(Rails.root.join('tmp/obt-nested-lists.json'),
           { email: U.email, password: PASSWORD, repo: repo.id, rows: rows.map(&:id), tissue: tissue.id, species: species.id, plain: plain.id }.to_json, perm: 0o600)
puts 'fixtures ready'
