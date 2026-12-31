# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# "Find an item" (GET /obt/find; find/, find_controller.rb): queries with expected and forbidden results through the running app's
# page, as a normal team member; filters; inheritance; permissions; the under-500 ms gate on 5,000 rows. Invented data only.
# Run through .trial/bin/guards.sh (disposable copies only).
load File.expand_path('inventory_helpers.rb', __dir__)
load File.expand_path('find_fixtures.rb', __dir__)
F = find_fixtures
S = OpenbenchTaskLayout::ItemSearch
ME = member('Finder')
CLIENT = Client.new.sign_in(ME.email, PASSWORD)
ALL = [F.supplies.repo.id, F.antibodies.repo.id].freeze

def find(q = nil, client: CLIENT, inventory: ALL, **filters)
  query = URI.encode_www_form([['q', q.to_s]] + inventory.map { |i| ['inventory[]', i] } + filters.map { |k, v| [k.to_s, v] })
  res = client.call(:get, "/obt/find?#{query}", form: true)
  doc = Nokogiri::HTML(res.body.to_s.force_encoding('UTF-8'))
  names = ->(table) { doc.css("table[data-e2e=#{table}] tbody tr td:first-child").map { |td| td.text.strip } }
  { code: res.code, doc: doc, main: names.('obt-find-main'), other: names.('obt-find-other-rows'),
    approximate: doc.text.include?('Approximate matches') }
end

CELL = ['6-well plate, treated', '12-well plate, treated', '96-well flat bottom plate', 'Low attachment 96 well plate'].freeze
PCR = ['96-well PCR plate, skirted', '384-well PCR plate'].freeze
ASSAY = ['Black 96-well assay microplate', 'White opaque multiwell 384'].freeze
WELL = (CELL + PCR + ASSAY + ['24well dish set']).freeze
FILM = '96-well plate sealing film'

# query => [must be in the main list, must not be in the main list]
QUERIES = {
  'well plate' => [WELL, [FILM, 'Hot plate stirrer', 'Petri dish 100 mm', 'Thermal cycler 96 well']],
  'wel plate' => [WELL, [FILM, 'Hot plate stirrer']],
  'well plates' => [WELL, [FILM]],
  'microplate' => [WELL, [FILM]],
  'microplates' => [WELL, [FILM]],
  'multi-well plates' => [WELL, [FILM]],
  'plates' => [WELL + [FILM, 'Hot plate stirrer', 'Mystery plate from the cold room'], ['Triton X-100']],
  'cell culture well plates' => [CELL, PCR + ASSAY + [FILM]],
  'tissue culture 96-well plate' => [['96-well flat bottom plate', 'Low attachment 96 well plate'], PCR + ['6-well plate, treated', FILM]],
  'TC-treated plates' => [CELL, PCR + ASSAY],
  'pcr plates' => [PCR, CELL + ASSAY + ['Adhesive PCR plate seal']],
  'pcr plate seal' => [['Adhesive PCR plate seal', 'Foil lid'], ['Petri dish 100 mm']],
  'cell culture' => [CELL + ['T75 flask', 'Cell scraper', 'Serological pipettes 10 ml', 'Lot 2041 of flasks'], ['PBS 10x', 'Triton X-100']],
  '96 well' => [['96-well flat bottom plate', FILM, 'Thermal cycler 96 well', '96-well PCR plate, skirted'], ['6-well plate, treated', '384-well PCR plate']],
  '96well' => [['96-well flat bottom plate', FILM], ['6-well plate, treated']],
  'pcr' => [PCR + ['PCR tube strips', 'Adhesive PCR plate seal'], ['6-well plate, treated']],
  'petri dish' => [['Petri dish 100 mm', 'Petri dishes 60mm'], ['24well dish set']],
  'hot plate' => [['Hot plate stirrer', 'Heating plate, ceramic'], CELL + [FILM]],
  'growth media' => [['DMEM high glucose', 'LB broth powder', 'RPMI 1640 medium'], ['PBS 10x']],
  'PBS' => [['PBS 10x', 'PBS tablets'], ['TE buffer', 'DMEM high glucose']],
  'Tris' => [['Tris base 1 kg', 'Tris-HCl pH 8', 'TE buffer'], ['Triton X-100', 'Glass beads']],
  'Triton' => [['Triton X-100'], ['Tris base 1 kg', 'Glass beads']],
  'boxes' => [['Cryovial box, 81 places', 'Freezer box cardboard'], ['PBS 10x']],
  'antibodies' => [ANTIBODIES.keys, ['PBS 10x']],
  'secondary antibody' => [['Goat anti-rabbit HRP', 'Donkey anti-mouse Alexa 488'], ['Anti-tubulin antibody']],
  'anti rabbit' => [['Goat anti-rabbit HRP'], ['Donkey anti-mouse Alexa 488']],
  'bacteria' => [['LB broth powder'], ['DMEM high glucose']],
  'room temperature' => [['Tris base 1 kg'], ['PBS 10x']],
  'mutagen' => [['Ethidium bromide'], ['PBS 10x']],
  '50 ml tubes' => [['50ml conical tubes'], ['15 ml conical tubes']],
  'culture flasks' => [['T75 flask', 'T25 flask', 'Lot 2041 of flasks'], ['DMEM high glucose']],
  'mystery' => [['Mystery plate from the cold room'], ['Unlabelled powder']]
}.freeze

section '1. Queries' do
  QUERIES.each do |q, (wanted, forbidden)|
    r = find(q)
    missing = wanted - r[:main]
    extra = forbidden & r[:main]
    check "#{q.inspect}: expected in the main list, forbidden not", r[:code] == '200' && missing.empty? && extra.empty?,
          "code #{r[:code]} missing #{missing} extra #{extra}"
  end
end

section '2. Tiers, typos, ID, nothing found' do
  r = find('well plate')
  check 'the sealing film is among the other matches', r[:other].include?(FILM), r[:other]
  r = find('cell culture well plates')
  check 'the PCR plate noted "not for cell culture" is only an other match', r[:other].include?('96-well PCR plate, skirted'), r[:other]
  check 'a typo is labelled approximate', find('wel plate')[:approximate] && !find('well plate')[:approximate]
  row = F.rows['PBS 10x']
  r = find("IT#{row.id}")
  check 'exact ID, first', r[:main].first == 'PBS 10x', r[:main]
  r = find('qqzzxx')
  check 'no result', r[:main].empty? && r[:other].empty? && r[:doc].at_css('[data-e2e=obt-find-none]')
end

section '3. Who sees what' do
  r = find('secret plate', inventory: [F.hidden.id] + ALL)
  check 'an inventory the member cannot read is not searched', (r[:main] + r[:other]).none? { |n| n.start_with?('Secret') }, r[:main]
  r = find('secret', inventory: [F.hidden.id])
  check 'asking for only that inventory falls back to nothing from it', (r[:main] + r[:other]).none? { |n| n.start_with?('Secret') }, r[:main]
  check 'it is not offered as a filter', r[:doc].css('input[name="inventory[]"]').none? { |i| i['value'] == F.hidden.id.to_s }
  r = find('archived')
  check 'an archived item is not found', r[:main].empty? && r[:other].empty?, r[:main]
  outsider = Client.new
  res = outsider.call(:get, '/obt/find?q=plate', form: true)
  check 'signed out: redirected to sign in', res.code == '302', res.code
end

section '4. Category chips and filters' do
  r = find('plate')
  chips = r[:doc].css('.obt-find__chips a').map { |a| a.text.strip }
  check 'chips with counts', chips.any? { |c| c.start_with?('Well plates > PCR plates (2)') }, chips
  r = find('plate', category: 'Well plates > PCR plates')
  check 'a chip filters', r[:main].sort == PCR.sort && r[:other].empty?, [r[:main], r[:other]]
  r = find('plate', script_name: '//evil.example')
  links = r[:doc].css('.obt-find a').map { |a| a['href'].to_s }
  check 'URL options in the query do not reach the links', r[:code] == '200' && links.none? { |h| h.include?('evil') }, links.grep(/evil/)
  r = find('', uncategorised: '1')
  check 'uncategorised only', r[:main].include?('Mystery plate from the cold room') && !r[:main].include?('PBS 10x') && !r[:main].include?('Lot 2041 of flasks'), r[:main]
  r = find('', in_stock: '1')
  check 'in stock: amount above 0 only', r[:main].sort == ['Lot 2041 of flasks', 'PBS 10x'], r[:main]
  r = find('', inventory: [F.antibodies.repo.id])
  check 'inventory filter', r[:main].sort == ANTIBODIES.keys.sort, r[:main]
end

section '5. Locations' do
  freezer = StorageLocation.create!(name: uniq('[blue] Freezer'), team: TEAM, created_by: U, metadata: {})
  box = StorageLocation.create!(name: uniq('Box'), team: TEAM, created_by: U, parent: freezer, container: true,
                                metadata: { display_type: 'grid', dimensions: [5, 5] })
  other = StorageLocation.create!(name: uniq('Shelf'), team: TEAM, created_by: U, metadata: {})
  StorageLocationRepositoryRow.create!(storage_location: box, repository_row: F.rows['PBS 10x'], created_by: U, metadata: { position: [2, 3] })
  r = find('', located: '1')
  check 'has a location', r[:main] == ['PBS 10x'], r[:main]
  check 'path and slot shown', r[:doc].text.include?("#{freezer.name} > #{box.name}, B3")
  check 'location filter covers the subtree', find('', location: freezer.id)[:main] == ['PBS 10x']
  check 'another location: nothing', find('', location: other.id)[:main].empty?
  box.discard
  check 'a deleted box is no placement', find('', located: '1')[:main].empty?
end

section '6. Performance: 5,000 rows under 500 ms' do
  big = inventory
  big.repo.update!(name: uniq('Find big'))
  category = list_column(big, 'Category')
  list = RepositoryListItem.create!(repository_column: category, data: 'Tubes', created_by: U, last_modified_by: U)
  words = %w(sterile rack conical filter buffer plate tube well culture sample)
  now = Time.current
  ids = RepositoryRow.insert_all!((1..5000).map do |i|
    { repository_id: big.repo.id, name: "#{words[i % 10]} #{words[(i / 10) % 10]} #{i}", created_by_id: U.id, last_modified_by_id: U.id,
      created_at: now, updated_at: now }
  end, returning: %w(id)).rows.flatten
  text = RepositoryColumn.create!(repository: big.repo, name: 'Keywords', data_type: 'RepositoryTextValue', created_by: U)
  ids.each_slice(1000) do |slice|
    values = RepositoryListValue.insert_all!(slice.map { { repository_list_item_id: list.id, created_by_id: U.id, last_modified_by_id: U.id, created_at: now, updated_at: now } }, returning: %w(id)).rows.flatten
    texts = RepositoryTextValue.insert_all!(slice.map { { data: '<p>sterile, 50ml tissue culture microplate</p>', created_by_id: U.id, last_modified_by_id: U.id, created_at: now, updated_at: now } }, returning: %w(id)).rows.flatten
    RepositoryCell.insert_all!(slice.each_with_index.flat_map do |row, i|
      [{ repository_row_id: row, repository_column_id: category.id, value_type: 'RepositoryListValue', value_id: values[i], created_at: now, updated_at: now },
       { repository_row_id: row, repository_column_id: text.id, value_type: 'RepositoryTextValue', value_id: texts[i], created_at: now, updated_at: now }]
    end)
  end
  find('tube', inventory: [big.repo.id]) # warm up code loading
  ms = ->(label, &blk) { t = Process.clock_gettime(Process::CLOCK_MONOTONIC); out = blk.call; puts "   #{label}: #{((Process.clock_gettime(Process::CLOCK_MONOTONIC) - t) * 1000).round} ms"; out }
  locations = ms.('locations') { S::Locations.new(TEAM, ->(_) { true }) }
  ActiveRecord::Base.uncached do
    catalog = ms.('catalog') { S::Catalog.new([big.repo.id], locations) }
    ms.('documents') { catalog.items.each { |i| S::Document.build(id: i.id, name: i.name, code: i.code, path: i.path, texts: ['sterile, 50ml tissue culture microplate']) } }
    ms.('search') { S::Matcher.search(catalog.items.map(&:document), 'well plate') }
  end
  t = Process.clock_gettime(Process::CLOCK_MONOTONIC); find('tube', inventory: [F.antibodies.repo.id]); puts "   empty-ish page baseline: #{((Process.clock_gettime(Process::CLOCK_MONOTONIC) - t) * 1000).round} ms"
  ['well plate', 'cell culture conical', 'bufer rack', ''].each do |q|
    times = 3.times.map do
      t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      find(q, inventory: [big.repo.id])
      (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t) * 1000
    end.sort
    puts "   #{q.inspect}: median #{times[1].round} ms"
    check "#{q.inspect} on 5,000 rows under 500 ms (median of 3)", times[1] < 500, "#{times[1].round} ms"
  end
end

finish!
