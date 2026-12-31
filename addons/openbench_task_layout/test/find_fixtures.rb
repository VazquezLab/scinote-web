# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Invented items for find_check.rb and floor_map_browser_fixtures.rb (loaded after inventory_helpers.rb). No real products.
TREE = [{ 'label' => 'Well plates', 'items' => ['Cell culture plates', 'PCR plates', 'Assay plates'] },
        { 'label' => 'Dishes and flasks', 'items' => ['Petri dishes', 'Culture flasks'] },
        { 'label' => 'Consumables', 'items' => ['Seals and films', 'Tubes', 'Storage boxes', 'Tips'] },
        { 'label' => 'Reagents', 'items' => ['Buffers', 'Growth media', 'Detergents'] },
        { 'label' => 'Equipment', 'items' => ['Hot plates', 'Thermal cyclers'] }].freeze

# name => category, extra: keywords, note, list (another list column), checklist
SUPPLIES = {
  '6-well plate, treated' => ['Cell culture plates', { keywords: 'sterile' }],
  '12-well plate, treated' => ['Cell culture plates', { keywords: 'sterile' }],
  '24well dish set' => ['Cell culture plates', {}],
  '96-well flat bottom plate' => ['Cell culture plates', { note: '<p>Tissue culture treated</p>' }],
  'Low attachment 96 well plate' => ['Cell culture plates', {}],
  '96-well PCR plate, skirted' => ['PCR plates', { note: 'Not for cell culture' }],
  '384-well PCR plate' => ['PCR plates', {}],
  'Black 96-well assay microplate' => ['Assay plates', {}],
  'White opaque multiwell 384' => ['Assay plates', {}],
  '96-well plate sealing film' => ['Seals and films', {}],
  'Adhesive PCR plate seal' => ['Seals and films', {}],
  'Foil lid' => ['Seals and films', { keywords: 'pcr plate seal' }],
  'Petri dish 100 mm' => ['Petri dishes', {}],
  'Petri dishes 60mm' => ['Petri dishes', {}],
  'T75 flask' => ['Culture flasks', { keywords: 'cell culture' }],
  'T25 flask' => ['Culture flasks', {}],
  '1.5 ml microcentrifuge tubes' => ['Tubes', {}],
  '15 ml conical tubes' => ['Tubes', {}],
  '50ml conical tubes' => ['Tubes', {}],
  'PCR tube strips' => ['Tubes', {}],
  'Cryovial box, 81 places' => ['Storage boxes', {}],
  'Freezer box cardboard' => ['Storage boxes', {}],
  'Pipette tips 200 ul' => ['Tips', {}],
  'PBS 10x' => ['Buffers', {}],
  'PBS tablets' => ['Buffers', {}],
  'Tris base 1 kg' => ['Buffers', { list: 'Room temperature' }],
  'Tris-HCl pH 8' => ['Buffers', {}],
  'TE buffer' => ['Buffers', { note: 'Contains Tris and EDTA' }],
  'Triton X-100' => ['Detergents', {}],
  'Tween 20' => ['Detergents', {}],
  'DMEM high glucose' => ['Growth media', {}],
  'LB broth powder' => ['Growth media', { keywords: 'bacteria' }],
  'RPMI 1640 medium' => ['Growth media', {}],
  'Hot plate stirrer' => ['Hot plates', {}],
  'Block heater' => ['Thermal cyclers', {}],
  'Thermal cycler 96 well' => ['Thermal cyclers', {}],
  'Heating plate, ceramic' => ['Hot plates', {}],
  'Mystery plate from the cold room' => [nil, {}],
  'Unlabelled powder' => [nil, {}],
  'Cell scraper' => [nil, { keywords: 'cell culture' }],
  'Serological pipettes 10 ml' => [nil, { note: 'For cell culture hoods' }],
  'Parafilm roll' => ['Seals and films', {}],
  'Glass beads' => [nil, { note: 'see [#Triton X-100~rep_item~zz] for washing' }],
  'Ethidium bromide' => [nil, { checklist: ['Toxic', 'Mutagen'] }]
}.freeze
ANTIBODIES = {
  'Anti-GFP rabbit polyclonal' => 'Primary antibodies', 'Anti-actin mouse monoclonal' => 'Primary antibodies',
  'Anti-tubulin antibody' => 'Primary antibodies', 'Goat anti-rabbit HRP' => 'Secondary antibodies',
  'Donkey anti-mouse Alexa 488' => 'Secondary antibodies'
}.freeze

FindFixtures = Struct.new(:supplies, :antibodies, :hidden, :rows, :parent, :lot, :archived, keyword_init: true)

def find_fixtures
  supplies = inventory
  supplies.repo.update!(name: uniq('Find supplies'))
  category = list_column(supplies, 'Category')
  items = TREE.flat_map { |g| g['items'] }.to_h { |l| [l, RepositoryListItem.create!(repository_column: category, data: l, created_by: U, last_modified_by: U).id] }
  category.update!(metadata: { tree: TREE })
  text = ->(inv, name) { RepositoryColumn.create!(repository: inv.repo, name: name, data_type: 'RepositoryTextValue', created_by: U) }
  keywords = text.(supplies, 'Keywords')
  note = text.(supplies, 'Note')
  storage = list_column(supplies, 'Storage')
  room = RepositoryListItem.create!(repository_column: storage, data: 'Room temperature', created_by: U, last_modified_by: U)
  hazard = list_column(supplies, 'Hazard', 'RepositoryChecklistValue')
  rows = {}
  SUPPLIES.each do |name, (cat, extra)|
    row = item(supplies, nil, name: name)
    RepositoryCell.create_with_value!(row, category, items.fetch(cat), U) if cat
    RepositoryCell.create_with_value!(row, keywords, extra[:keywords], U) if extra[:keywords]
    RepositoryCell.create_with_value!(row, note, extra[:note], U) if extra[:note]
    RepositoryCell.create_with_value!(row, storage, room.id, U) if extra[:list]
    if extra[:checklist]
      ids = extra[:checklist].map { |d| RepositoryChecklistItem.create!(repository_column: hazard, data: d, created_by: U, last_modified_by: U).id }
      RepositoryCell.create_with_value!(row, hazard, ids, U)
    end
    rows[name] = row
  end
  # a lot with blank category and keywords inherits its parent's
  parent = rows['T75 flask']
  lot = item(supplies, 3, name: 'Lot 2041 of flasks')
  RepositoryRowConnection.create!(parent: parent, child: lot, created_by: U, last_modified_by: U)
  item_stock = ->(row, amount) do
    RepositoryStockValue.create!(amount: amount, repository_stock_unit_item: supplies.vial, created_by: U, last_modified_by: U,
                                 repository_cell_attributes: { repository_row: row, repository_column: supplies.col })
  end
  item_stock.(rows['PBS 10x'], 4)
  item_stock.(rows['PBS tablets'], 0)
  archived = item(supplies, nil, name: 'Archived 6-well plate')
  RepositoryCell.create_with_value!(archived, category, items.fetch('Cell culture plates'), U)
  archived.update!(archived: true, archived_by: U, archived_on: Time.current)

  antibodies = inventory
  antibodies.repo.update!(name: uniq('Find antibodies'))
  type = list_column(antibodies, 'Category')
  ids = ANTIBODIES.values.uniq.to_h { |l| [l, RepositoryListItem.create!(repository_column: type, data: l, created_by: U, last_modified_by: U).id] }
  ANTIBODIES.each do |name, cat|
    rows[name] = item(antibodies, nil, name: name)
    RepositoryCell.create_with_value!(rows[name], type, ids.fetch(cat), U)
  end

  hidden = Repository.create!(name: uniq('Find hidden'), team: TEAM, created_by: U)
  RepositoryRow.create!(repository: hidden, name: 'Secret 96-well plate', created_by: U, last_modified_by: U)
  FindFixtures.new(supplies: supplies, antibodies: antibodies, hidden: hidden, rows: rows, parent: parent, lot: lot, archived: archived)
end
