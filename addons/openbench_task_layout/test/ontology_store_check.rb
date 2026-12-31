# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Ontology store (plan .trial/plans/ontology-menus/plan-v4.md §1, §2, §4): the loader (checksum, kept prefixes, obsolete / replaced_by /
# alt_id, edges, one-transaction swap), ID spellings, the browse and search endpoints, label refresh on a new release (tree rewritten,
# collision qualifier), option IDs kept through copies and dropped with the option, the weekly-check section. Synthetic fixture only.
# Run only through .trial/bin/guards.sh.
load File.expand_path('ontology_helpers.rb', __dir__)
require 'tmpdir'

DIR = Dir.mktmpdir('obt-ontology')
def get(client, path) = client.call(:get, path)
A = O::SCOPES['anatomy']
C = O::SCOPES['cell']

section '1. Loader: checksum, kept terms, obsolete, alt_id, edges' do
  load_fixture!
  before = [OpenbenchTaskLayout::OntologyTerm.count, OpenbenchTaskLayout::OntologyRelease.where(current: true).pick(:id)]
  refused = begin
    O.load!(FIXTURE, sha256: '0' * 64)
    false
  rescue O::ChecksumMismatch
    true
  end
  check 'a file whose sha256 is not the pinned one is refused, nothing changed',
        refused && before == [OpenbenchTaskLayout::OntologyTerm.count, OpenbenchTaskLayout::OntologyRelease.where(current: true).pick(:id)], before
  stats = load_fixture!
  check 'UBERON + CL kept, GO dropped (17 terms, 2 obsolete)', stats.values_at(:terms, :live, :obsolete, :uberon, :cl) == [17, 15, 2, 13, 4], stats
  check 'version from owl:versionInfo', stats[:version] == '2099-01-01' && OpenbenchTaskLayout::OntologyRelease.where(current: true).count == 1, stats
  edges = OpenbenchTaskLayout::OntologyEdge.where(child: 'UBERON:0002048').pluck(:parent, :relation).sort
  check 'is_a and part_of (written "part_of" or BFO:0000050) kept; other relations dropped',
        edges == [['UBERON:0000062', 'is_a'], ['UBERON:0001004', 'part_of']] &&
          OpenbenchTaskLayout::OntologyEdge.exists?(child: 'UBERON:0010867', parent: 'UBERON:0010856', relation: 'part_of'), edges
  lung = OpenbenchTaskLayout::OntologyTerm.find('UBERON:0002048')
  check 'EXACT / RELATED synonyms kept, BROAD dropped', lung.synonyms == ['pulmo'], lung.synonyms
  check 'an obsolete term resolves to its replacement', O.resolve('UBERON:0009999')&.curie == 'UBERON:0002048'
  check 'an obsolete term without a replacement resolves to nothing', O.resolve('UBERON:0008888').nil?
  check 'an alt_id resolves to its term', O.resolve('UBERON:0007100')&.curie == 'UBERON:0000948'
  check 'a second load replaces the first in place (no duplicates, one current release)',
        (load_fixture! && OpenbenchTaskLayout::OntologyTerm.count == 17 && OpenbenchTaskLayout::OntologyRelease.where(current: true).count == 1)
end

section '2. ID spellings and splitting' do
  spellings = ['UBERON:0002048', 'uberon:2048', 'UBERON_0002048', 'UBERON 0002048', 'http://purl.obolibrary.org/obo/UBERON_0002048']
  check 'every accepted spelling normalises to UBERON:0002048', spellings.map { |s| O.normalize(s) }.uniq == ['UBERON:0002048'], spellings.map { |s| O.normalize(s) }
  check 'not IDs: other prefixes, 8+ digits, words', [O.normalize('GO:0008150'), O.normalize('CL:12345678'), O.normalize('lung')].compact.empty?
  check '"name [ID]" and "ID name" split into both parts',
        O.split('lung [UBERON:0002048]') == ['UBERON:0002048', 'lung'] && O.split('CL_0000057 fibroblast') == ['CL:0000057', 'fibroblast'] &&
          O.split('lung') == [nil, 'lung'], [O.split('lung [UBERON:0002048]'), O.split('CL_0000057 fibroblast')]
end

section '3. Name matching for the import' do
  check 'label', O.match_name(A, 'Lung').first(2) == [OpenbenchTaskLayout::OntologyTerm.find('UBERON:0002048'), :label]
  check 'synonym', O.match_name(A, 'pulmo')[1] == :synonym && O.match_name(C, 'B lymphocyte').first.curie == 'CL:0000236'
  check 'a typo matches by similarity (flagged)', O.match_name(A, 'plagiopatagum').then { |t, h| t&.curie == 'UBERON:0010867' && h == :similar }
  check 'a short typo matches within one edit', O.match_name(A, 'lnug').then { |t, h| t&.curie == 'UBERON:0002048' && h == :similar }, O.match_name(A, 'lnug')
  check 'nothing close: unknown', O.match_name(A, 'zzzzqqq')[1] == :unknown
  check 'scope: a cell type is not found among anatomy terms', O.match_name(A, 'fibroblast').first.nil?
end

section '4. Browse and search endpoints' do
  inv = inventory
  col = bound_col(inv, 'anatomy')
  cell = bound_col(inv, 'cell')
  q = ->(path, c = col) { json(get(WEB, "/obt/ontology/#{path}#{path.include?('?') ? '&' : '?'}column_id=#{c.id}")) }
  roots = q.call('children')
  check 'roots of the anatomy scope', roots.map { |e| e['curie'] } == ['UBERON:0001062'] && roots.first['has_children'] == true, roots
  organ = q.call('children?node=UBERON:0000062')
  lung = organ.find { |e| e['curie'] == 'UBERON:0002048' }
  check 'children carry label, relation, has_children, path', lung && lung['label'] == 'lung' && lung['relation'] == 'is_a' &&
                                                               lung['has_children'] == false && lung.key?('path'), organ
  resp = q.call('children?node=UBERON:0001004')
  check 'part_of children listed with relation part_of', resp.map { |e| [e['curie'], e['relation']] } == [['UBERON:0002048', 'part_of']], resp
  check 'the node accepts any ID spelling', q.call('children?node=uberon_62').map { |e| e['curie'] }.include?('UBERON:0002048')
  s = q.call('search?q=pulmo')
  check 'search by synonym, with the path', s.first&.dig('curie') == 'UBERON:0002048' && s.first['path'].include?('organ'), s
  check 'search by ID spelling', q.call('search?q=UBERON_2048').map { |e| e['curie'] } == ['UBERON:0002048']
  check 'search an alt_id: the term it now belongs to', q.call('search?q=UBERON:0007100').map { |e| e['curie'] } == ['UBERON:0000948']
  check 'search "flight membrane" finds patagium', q.call('search?q=flight membrane').first&.dig('curie') == 'UBERON:0010856'
  check 'search stays in the column scope', q.call('search?q=fibroblast').empty? && q.call('search?q=fibroblast', cell).first&.dig('curie') == 'CL:0000057'
  check 'obsolete terms are not offered', q.call('search?q=obsolete').empty?
  check 'at most 50 results', q.call('search?q=a').size <= 50
  plain = list_column(inv, uniq('Plain'))
  check 'a column without ontology: 422', get(WEB, "/obt/ontology/children?column_id=#{plain.id}").code == '422'
  check 'an unknown column: 404', get(WEB, '/obt/ontology/children?column_id=0').code == '404'
  other_team = Team.create!(name: uniq('Other team'), created_by: U)
  stranger = member('Stranger', team: other_team)
  sc = Client.new.sign_in(stranger.email, PASSWORD)
  check "someone who cannot read the inventory: 404", get(sc, "/obt/ontology/search?q=lung&column_id=#{col.id}").code == '404'
  reader = member('Reader', role: UserRole.find_predefined_viewer_role)
  rc = Client.new.sign_in(reader.email, PASSWORD)
  check 'a viewer of the inventory can browse', get(rc, "/obt/ontology/search?q=lung&column_id=#{col.id}").code == '200'
  terms = json(get(WEB, "/obt/ontology/column_terms?column_id=#{col.id}"))
  check 'column_terms lists the options with their IDs', terms == [], terms
end

section '5. Label refresh on a new release (tree rewritten, collision qualifier)' do
  inv = inventory
  col = bound_col(inv, 'anatomy', ['lung', 'heart', 'pulmonary organ'])
  lung, heart = items_of(col).sort_by(&:id).first(2)
  map!(lung, 'UBERON:0002048')
  map!(heart, 'UBERON:0000948')
  col.reload.update!(tree: [{ 'label' => 'Organs', 'items' => %w(lung heart) }])
  path = fixture_variant(DIR) { |t| t.sub("name: lung\n", "name: pulmonary organ\n").sub("name: heart\n", "name: cardiac organ\n") }
  stats = load_fixture!(path)
  labels = items_of(col).sort_by(&:id).map(&:data)
  check 'renamed terms rename their options; a clash gets the ID as qualifier', labels == ['pulmonary organ (UBERON:0002048)', 'cardiac organ', 'pulmonary organ'] &&
                                                                               stats[:labels_refreshed] == 2, [labels, stats]
  check 'the nested menu follows', RepositoryColumn.find(col.id).tree == [{ 'label' => 'Organs', 'items' => ['pulmonary organ (UBERON:0002048)', 'cardiac organ'] }],
        RepositoryColumn.find(col.id).tree
  check 'the option rows (and their cells) are the same', [lung.reload.id, heart.reload.id] == items_of(col).sort_by(&:id).first(2).map(&:id)
  load_fixture!
  check 'loading the old release renames them back', items_of(col).sort_by(&:id).map(&:data) == ['lung', 'heart', 'pulmonary organ'], items_of(col).map(&:data)
end

section '6. Option IDs survive copies and leave with the option' do
  inv = inventory
  col = bound_col(inv, 'anatomy', ['lung'], type: 'RepositoryChecklistValue')
  opt = items_of(col).first
  map!(opt, 'UBERON:0002048')
  copy = opt.deep_dup
  copy.repository_column = bound_col(inv, 'anatomy', [], type: 'RepositoryChecklistValue')
  copy.save!
  check 'a copied option (snapshot / inventory copy) keeps its ID', curie_of(copy) == 'UBERON:0002048' && copy.id != opt.id
  opt.destroy!
  check 'deleting the option removes its ID row', !OT.exists?(option_type: 'RepositoryChecklistItem', option_id: opt.id) && curie_of(copy) == 'UBERON:0002048'
  col2 = bound_col(inv, 'anatomy', ['heart'])
  map!(items_of(col2).first, 'UBERON:0000948')
  check 'a label maps to one ID per column (unique per option)', begin
    map!(items_of(col2).first, 'UBERON:0002048')
    false
  rescue ActiveRecord::RecordNotUnique
    true
  end
end

section '7. Column setting: list and checklist only, scope from the fixed list' do
  inv = inventory
  c = bound_col(inv, 'anatomy', type: 'RepositoryChecklistValue')
  check 'a checklist column takes the setting', RepositoryColumn.find(c.id).ontology == { 'scope' => 'anatomy' }
  bad = { 'an unknown scope' => { scope: 'genes' }, 'an extra key' => { scope: 'cell', root: 'CL:0000000' }, 'not a hash' => 'anatomy' }
  bad.each do |label, value|
    col = RepositoryColumn.find(c.id)
    check "refused: #{label}", !col.update(ontology: value) && RepositoryColumn.find(c.id).ontology == { 'scope' => 'anatomy' }, col.errors.full_messages
  end
  text = RepositoryColumn.create!(repository: inv.repo, name: uniq('Text'), data_type: 'RepositoryTextValue', created_by: U)
  check 'refused on a text column', !text.update(ontology: { scope: 'anatomy' }), text.errors.full_messages
  col = RepositoryColumn.find(c.id)
  col.update!(ontology: '')
  check 'blank removes it', !RepositoryColumn.find(c.id).metadata.key?('ontology'), RepositoryColumn.find(c.id).metadata
end

section '8. Weekly check: options whose term became obsolete' do
  inv = inventory
  col = bound_col(inv, 'anatomy', ['old wing fold', 'old lobe'])
  a, b = items_of(col).sort_by(&:id)
  map!(a, 'UBERON:0008888')
  map!(b, 'UBERON:0009999')
  rows = OpenbenchTaskLayout::Reports::Audit.new(TEAM).sections.find { |s| s[:title] == 'Obsolete ontology terms' }&.dig(:rows).to_a
  mine = rows.select { |r| r[2] == col.name }
  check 'listed with the replacement when there is one', mine.sort == [['old lobe (UBERON:0009999)', inv.repo.name, col.name, 'UBERON:0002048'],
                                                                      ['old wing fold (UBERON:0008888)', inv.repo.name, col.name, 'no replacement given']], mine
end

section '9. Negative control: the loader really swaps (a bad file leaves the previous release)' do
  broken = fixture_variant(DIR) { |t| t.sub("id: UBERON:0002048\nname: lung", "id: UBERON:0002048\nname: lung\nname: second") + "\n[Term]\nid: UBERON:0000062\nname: dup\n" }
  failed = begin
    load_fixture!(broken)
    false
  rescue StandardError
    true
  end
  check 'a file with a duplicate ID fails and the previous release stays current',
        failed && OpenbenchTaskLayout::OntologyTerm.find('UBERON:0000062').label == 'organ' && OpenbenchTaskLayout::OntologyRelease.where(current: true).count == 1
end

restore_release!
FileUtils.rm_rf(DIR)
finish!
