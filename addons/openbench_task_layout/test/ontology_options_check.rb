# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Options of ontology-bound list and checklist columns (plan .trial/plans/ontology-menus/plan-v4.md §2, §3): POST …/options with a CURIE
# (list and checklist; existing option reused, unmapped same-label option adopted, label collision qualifier, scope, permissions, no
# activity), the column payloads (index_new and the item card) with per-option IDs, Manage columns keeping option rows by id (rename keeps
# ID and cells; tree follows), the checklist service (one transaction, count, cap from ENV, tree pruning). Synthetic fixture only.
# Run only through .trial/bin/guards.sh.
load File.expand_path('ontology_helpers.rb', __dir__)

def base(repo) = "/repositories/#{repo.id}/repository_columns"
def kind(column) = column.repository_checklist_value? ? 'checklist_columns' : 'list_columns'
def add!(client, column, **body) = client.call(:post, "#{base(column.repository)}/#{kind(column)}/#{column.id}/options", body)
def attrs_key(column) = column.repository_checklist_value? ? :repository_checklist_items_attributes : :repository_list_items_attributes
def upd!(column, items, **extra)
  WEB.call(:patch, "#{base(column.repository)}/#{kind(column)}/#{column.id}", { repository_column: { name: column.name, attrs_key(column) => items }.merge(extra) })
end

load_fixture!

%w(RepositoryListValue RepositoryChecklistValue).each_with_index do |type, n|
  section "#{n + 1}. Adding by ID (#{type})" do
    inv = inventory
    col = bound_col(inv, 'anatomy', ['skin of body', 'heart'], type: type)
    acts = Activity.count
    r = add!(WEB, col, curie: 'uberon_2048')
    body = json(r)
    check 'a new term: 201 with id, label from the ontology, curie, created', r.code == '201' && body['label'] == 'lung' && body['curie'] == 'UBERON:0002048' &&
                                                                         body['created'] == true && body['id'].is_a?(Integer), [r.code, body]
    again = json(add!(WEB, col, curie: 'UBERON:0002048'))
    check 'the same term again: the same option, created false', again['id'] == body['id'] && again['created'] == false, again
    skin = items_of(col).find { |o| o.data == 'skin of body' }
    adopt = json(add!(WEB, col, curie: 'UBERON:0002097'))
    check 'an unmapped option with the same label is adopted (no duplicate)', adopt['id'] == skin.id && curie_of(skin) == 'UBERON:0002097', adopt
    heart = items_of(col).find { |o| o.data == 'heart' }
    map!(heart, 'UBERON:0001255') # a lab mistake: "heart" mapped to another term
    q = json(add!(WEB, col, curie: 'UBERON:0000948'))
    check 'a label already used by another ID gets the ID as qualifier', q['label'] == 'heart (UBERON:0000948)', q
    check 'an alt_id adds its current term', json(add!(WEB, col, curie: 'UBERON:0007100'))['id'] == q['id']
    check 'an obsolete term adds its replacement', json(add!(WEB, col, curie: 'UBERON:0009999'))['id'] == body['id']
    check 'a cell type on an anatomy column: 422', add!(WEB, col, curie: 'CL:0000057').code == '422'
    check 'an unknown ID: 422', add!(WEB, col, curie: 'UBERON:0000001').code == '422'
    check 'free text on a bound column that is not open: 422', add!(WEB, col, data: 'my tissue').code == '422'
    check 'newly added options make no activity', Activity.count == acts, Activity.count - acts
    viewer = member('Onto Viewer', role: UserRole.find_predefined_viewer_role)
    UserAssignment.create!(assignable: inv.repo, user: viewer, team: TEAM, user_role: UserRole.find_predefined_viewer_role, assigned: :manually, assigned_by: U)
    check 'a viewer: 403', add!(Client.new.sign_in(viewer.email, PASSWORD), col, curie: 'UBERON:0000062').code == '403'
    plain = type == 'RepositoryListValue' ? list_column(inv, uniq('Plain')) : list_column(inv, uniq('Plain'), type)
    check 'a column that is neither open nor bound: 403', add!(WEB, plain, data: 'x').code == '403'
    if type == 'RepositoryChecklistValue'
      open = RepositoryColumn.create!(repository: inv.repo, name: uniq('Open checklist'), data_type: type, created_by: U, metadata: { delimiter: 'semicolon', open: true })
      r1 = json(add!(WEB, open, data: '  Myotis   lucifugus '))
      r2 = json(add!(WEB, open, data: 'myotis lucifugus'))
      check 'an open checklist takes free text (squished, case-insensitive dedupe, curie nil)', r1['label'] == 'Myotis lucifugus' && r1['curie'].nil? &&
                                                                                                r2['id'] == r1['id'] && r2['created'] == false, [r1, r2]
    end
  end
end

section '3. Column payloads carry the option IDs and the add path' do
  inv = inventory
  col = bound_col(inv, 'cell', %w(fibroblast fibroblast-like), type: 'RepositoryChecklistValue')
  fib = items_of(col).find { |o| o.data == 'fibroblast' }
  map!(fib, 'CL:0000057')
  cols = json(WEB.call(:get, "#{base(inv.repo)}/index_new"))
  entry = Array(cols['data'] || cols).map { |c| c['attributes'] || c }.find { |c| c['name'] == col.name }
  check 'index_new: each option with curie (nil for lab terms), metadata.ontology, add_option_path',
        entry && entry['column_items'].to_h { |i| [i['label'], i['curie']] } == { 'fibroblast' => 'CL:0000057', 'fibroblast-like' => nil } &&
          entry.dig('metadata', 'ontology') == { 'scope' => 'cell' } && entry['add_option_path'].to_s.end_with?("/checklist_columns/#{col.id}/options"), entry
  row = item(inv)
  card = json(WEB.call(:get, "/repositories/#{inv.repo.id}/repository_rows/#{row.id}.json"))
  ls = card['custom_columns'].find { |c| c['id'] == col.id }&.dig('list_settings')
  check 'item card: list_settings for a checklist with items [id, label, curie], ontology, multiple, add path',
        ls && ls['items'].map(&:last).sort_by(&:to_s) == [nil, 'CL:0000057'].sort_by(&:to_s) && ls['ontology'] == { 'scope' => 'cell' } &&
          ls['multiple'] == true && ls['add_option_path'].to_s.include?("/checklist_columns/#{col.id}/options"), ls
  plain = list_column(inv, uniq('Plain'))
  pe = Array(json(WEB.call(:get, "#{base(inv.repo)}/index_new")).then { |j| j['data'] || j }).map { |c| c['attributes'] || c }.find { |c| c['name'] == plain.name }
  check 'a plain list: no add path', pe && pe['add_option_path'].nil?, pe
end

%w(RepositoryListValue RepositoryChecklistValue).each_with_index do |type, n|
  section "#{n + 4}. Manage columns keeps options by id (#{type})" do
    inv = inventory
    col = bound_col(inv, 'anatomy', %w(lung heart trachea), type: type)
    lung, heart, trachea = %w(lung heart trachea).map { |l| items_of(col).find { |o| o.data == l } }
    map!(lung, 'UBERON:0002048')
    col.reload.update!(tree: [{ 'label' => 'Organs', 'items' => %w(lung heart trachea) }])
    row = item(inv)
    cell_value = if type == 'RepositoryChecklistValue'
                   RepositoryChecklistValue.create!(repository_checklist_items: [lung], created_by: U, last_modified_by: U,
                                                    repository_cell_attributes: { repository_row: row, repository_column: col })
                 else
                   RepositoryListValue.create!(repository_list_item: lung, created_by: U, last_modified_by: U,
                                               repository_cell_attributes: { repository_row: row, repository_column: col })
                 end
    r = upd!(col, [{ id: lung.id, data: 'lungs (lab)' }, { id: heart.id, data: 'heart' }, { data: 'kidney' }])
    after = items_of(col).to_h { |o| [o.data, o.id] }
    check 'renamed by id: same row, the ID kept; unsent deleted; new created', r.code == '200' && after['lungs (lab)'] == lung.id && curie_of(lung.reload) == 'UBERON:0002048' &&
                                                                               !after.key?('trachea') && after.key?('kidney') && after['heart'] == heart.id, [r.code, after]
    check 'the cell keeps its value', cell_value.reload.then { |v| type == 'RepositoryChecklistValue' ? v.repository_checklist_items.map(&:id) == [lung.id] : v.repository_list_item_id == lung.id }
    check 'the nested menu follows the rename and drops the deleted option',
          RepositoryColumn.find(col.id).tree == [{ 'label' => 'Organs', 'items' => ['lungs (lab)', 'heart'] }], RepositoryColumn.find(col.id).tree
    r = upd!(col, [{ id: heart.id, data: 'lungs (lab)' }, { id: lung.id, data: 'heart' }])
    swapped = items_of(col).to_h { |o| [o.id, o.data] }
    check 'two options swap labels in one save', r.code == '200' && swapped[lung.id] == 'heart' && swapped[heart.id] == 'lungs (lab)', [r.code, swapped]
    check 'the same label twice is kept once', upd!(col, [{ data: 'x1' }, { data: 'x1' }]).code == '200' && items_of(col).map(&:data) == ['x1']
    check 'trachea was not orphaned in the ID table', !OT.exists?(option_type: trachea.class.name, option_id: trachea.id)
  end
end

section '6. Checklist cap (ENV, default 500) and one transaction' do
  check 'the default cap is 500', Constants::REPOSITORY_CHECKLIST_ITEMS_PER_COLUMN == 500
  out = `REPOSITORY_CHECKLIST_ITEMS_PER_COLUMN=7 bin/rails runner 'print Constants::REPOSITORY_CHECKLIST_ITEMS_PER_COLUMN' 2>/dev/null`.strip.lines.last.to_s
  check 'REPOSITORY_CHECKLIST_ITEMS_PER_COLUMN sets it', out == '7', out
  inv = inventory
  col = bound_col(inv, 'anatomy', %w(a b), type: 'RepositoryChecklistValue')
  ids = items_of(col).map(&:id).sort
  big = (1..501).map { |i| { data: "opt #{i}" } }
  svc = RepositoryColumns::UpdateChecklistColumnService.new(user: U, team: TEAM, column: RepositoryColumn.find(col.id),
                                                            params: { name: col.name, repository_checklist_items_attributes: big }).call
  check 'over the cap: refused, nothing changed', !svc.succeed? && items_of(col).map(&:id).sort == ids, svc.errors
  svc = RepositoryColumns::UpdateChecklistColumnService.new(user: U, team: TEAM, column: RepositoryColumn.find(col.id),
                                                            params: { name: col.name, metadata: { tree: [{ 'label' => 'G', 'items' => ['zzz'] }] },
                                                                      repository_checklist_items_attributes: [{ data: 'a' }, { data: 'c' }] }).call
  check 'an invalid column setting rolls the option changes back too', !svc.succeed? && items_of(col).map(&:data).sort == %w(a b), [svc.errors, items_of(col).map(&:data)]
  col.reload.update!(tree: [{ 'label' => 'G', 'items' => %w(a b) }])
  items_of(col).find { |o| o.data == 'b' }.destroy!
  check 'deleting a checklist option prunes it from the tree', RepositoryColumn.find(col.id).tree == [{ 'label' => 'G', 'items' => ['a'] }], RepositoryColumn.find(col.id).tree
  check 'a checklist column takes tree and open', RepositoryColumn.find(col.id).valid? &&
                                                   RepositoryColumn.create(repository: inv.repo, name: uniq('Open cl'), data_type: 'RepositoryChecklistValue', created_by: U,
                                                                           metadata: { delimiter: 'semicolon', open: true }).persisted?
end

section '7. Negative control: without the id, a rename loses the option ID (so section 4 tests the id matching)' do
  inv = inventory
  col = bound_col(inv, 'anatomy', %w(lung))
  lung = items_of(col).first
  map!(lung, 'UBERON:0002048')
  upd!(col, [{ data: 'lungs (lab)' }])
  check 'sent without its id, the renamed option is a new row with no ID', items_of(col).first.id != lung.id && curie_of(items_of(col).first).nil?
end

restore_release!
finish!
