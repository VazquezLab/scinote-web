# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Nested menus (`tree`) and open lists (`open`) for inventory list columns (core change, owner 2026-12-30; plan
# .trial/plans/nested-lists/plan-v2.md): validation in the model, settings kept across edits, the tree pruned when an option is deleted,
# and the add-option endpoint (permissions, case-insensitive dedupe, 500 cap, concurrency, no activity). Run only through .trial/bin/guards.sh.
load File.expand_path('inventory_helpers.rb', __dir__)

def base(repo) = "/repositories/#{repo.id}/repository_columns"
def upd!(repo, column, attrs) = WEB.call(:patch, "#{base(repo)}/list_columns/#{column.id}", { repository_column: attrs })
def add!(client, repo, column, text) = client.call(:post, "#{base(repo)}/list_columns/#{column.id}/options", { data: text })
def fresh(column) = RepositoryColumn.find(column.id)
def list_col(inv, options, **meta)
  c = RepositoryColumn.new(repository: inv.repo, name: uniq('List'), data_type: 'RepositoryListValue', created_by: U, metadata: { delimiter: 'auto' }.merge(meta))
  options.each { |o| c.repository_list_items.build(data: o, created_by: U, last_modified_by: U) }
  c.save!
  c
end
TREE = [{ 'label' => 'Integument', 'items' => ['skin of body', 'plagiopatagium'] },
        { 'label' => 'Respiratory', 'items' => ['lung'], 'groups' => [{ 'label' => 'Upper', 'items' => ['trachea'] }] }].freeze
OPTS = ['skin of body', 'plagiopatagium', 'lung', 'trachea', 'heart'].freeze

section '1. Tree validation in the model (refused trees leave the column unchanged)' do
  inv = inventory
  c = list_col(inv, OPTS)
  c.update!(tree: TREE)
  check 'a valid two-level tree is stored', fresh(c).tree == TREE, fresh(c).metadata
  bad = {
    'a leaf that is not an option' => [{ 'label' => 'X', 'items' => ['liver'] }],
    'the same option twice' => [{ 'label' => 'A', 'items' => ['lung'] }, { 'label' => 'B', 'items' => ['lung'] }],
    'three levels' => [{ 'label' => 'A', 'groups' => [{ 'label' => 'B', 'groups' => [{ 'label' => 'C', 'items' => ['lung'] }] }] }],
    'a label over 100 characters' => [{ 'label' => 'x' * 101, 'items' => ['lung'] }],
    'not a list' => { 'label' => 'A' },
    'a group without a label' => [{ 'items' => ['lung'] }],
    'an unknown key' => [{ 'label' => 'A', 'items' => ['lung'], 'colour' => 'red' }]
  }
  bad.each do |label, tree|
    col = fresh(c)
    ok = !col.update(tree: tree)
    check "refused: #{label}", ok && fresh(c).tree == TREE, [col.errors.full_messages, fresh(c).metadata]
  end
  col = fresh(c)
  check 'refused: grouped and open together', !col.update(open: true) && fresh(c).metadata['open'].nil?, col.errors.full_messages
  text = RepositoryColumn.create!(repository: inv.repo, name: uniq('Text'), data_type: 'RepositoryTextValue', created_by: U)
  check 'refused: a tree on a text column', !text.update(tree: [{ 'label' => 'A', 'items' => [] }]) && !text.update(open: true), text.errors.full_messages
  col = fresh(c)
  col.update!(tree: nil)
  check 'tree: nil clears it', fresh(c).metadata.key?('tree') == false, fresh(c).metadata
  o = list_col(inv, ['Myotis lucifugus'], open: 'true')
  check 'open "true" stored as true; false clears it', fresh(o).open == true && (fresh(o).update!(open: false) || true) && fresh(o).metadata.key?('open') == false, fresh(o).metadata
end

section '2. Tree and open survive edits of other settings (Manage columns requests), and vice versa' do
  inv = inventory
  c = list_col(inv, OPTS, tree: TREE)
  upd!(inv.repo, c, { name: c.name, description: 'Tissue sampled', width: 300, repository_list_items_attributes: OPTS.map { |o| { data: o } } })
  check 'description and width added, tree kept', fresh(c).tree == TREE && fresh(c).description == 'Tissue sampled' && fresh(c).width == 300, fresh(c).metadata
  upd!(inv.repo, c, { name: c.name, repository_list_items_attributes: (OPTS + ['kidney']).map { |o| { data: o } } })
  check 'an option added in Manage columns: tree kept, the new option exists (shown under Other by the menu)',
        fresh(c).tree == TREE && fresh(c).repository_list_items.pluck(:data).include?('kidney'), fresh(c).metadata
  o = list_col(inv, ['Myotis lucifugus'], open: true)
  upd!(inv.repo, o, { name: o.name, wrap: true, repository_list_items_attributes: [{ data: 'Myotis lucifugus' }] })
  check 'open kept after a wrap edit', fresh(o).open == true && fresh(o).metadata['wrap'] == true, fresh(o).metadata
end

section '3. Deleting an option prunes it from the tree, so later edits still work' do
  inv = inventory
  c = list_col(inv, OPTS, tree: TREE)
  res = upd!(inv.repo, c, { name: c.name, repository_list_items_attributes: (OPTS - ['trachea']).map { |o| { data: o } } })
  expected = [TREE[0], { 'label' => 'Respiratory', 'items' => ['lung'] }]
  check 'option removed in Manage columns: its leaf and the now-empty sub-group are gone', res.code.to_i < 300 && fresh(c).tree == expected, [res.code, fresh(c).tree]
  res2 = upd!(inv.repo, c, { name: "#{c.name} renamed", width: 250, repository_list_items_attributes: (OPTS - ['trachea']).map { |o| { data: o } } })
  check 'then renaming and setting a width succeed', res2.code.to_i < 300 && fresh(c).name.end_with?('renamed') && fresh(c).width == 250, [res2.code, res2.body[0, 200]]
  fresh(c).repository_list_items.find_by(data: 'lung').destroy!
  check 'a direct destroy (e.g. the v1 API) prunes too; an empty group disappears', fresh(c).tree == [TREE[0]], fresh(c).tree
  upd!(inv.repo, c, { name: fresh(c).name, repository_list_items_attributes: ['heart', 'kidney'].map { |o| { data: o } } })
  check 'removing every tree option drops the tree altogether', !fresh(c).metadata.key?('tree'), fresh(c).metadata
end

section '4. Adding an option to an open list (POST …/options)' do
  inv = inventory
  o = list_col(inv, ['Myotis lucifugus'], open: true)
  editor = member('Nested Editor')
  ec = Client.new.sign_in(editor.email, PASSWORD)
  acts = Activity.count
  res = add!(ec, inv.repo, o, '  Myotis   yumanensis ')
  item = fresh(o).repository_list_items.find_by(data: 'Myotis yumanensis')
  check 'a member who can edit items adds an option (squished), 201', res.code == '201' && item && json(res)['label'] == 'Myotis yumanensis', [res.code, res.body[0, 200]]
  check 'the option records who added it', item&.created_by_id == editor.id, item&.created_by_id
  check 'no activity in the feed for it (owner)', Activity.count == acts, Activity.count - acts
  again = add!(ec, inv.repo, o, 'myotis LUCIFUGUS')
  check 'same text in another case returns the existing option (200), no duplicate', again.code == '200' && json(again)['value'] == fresh(o).repository_list_items.find_by(data: 'Myotis lucifugus').id &&
        fresh(o).repository_list_items.count == 2, [again.code, again.body[0, 200]]
  spc = add!(ec, inv.repo, o, 'Tolypeutes spc.')
  check '"<Genus> spc." is accepted', spc.code == '201' && fresh(o).repository_list_items.exists?(data: 'Tolypeutes spc.'), spc.code
  check 'blank refused (422)', add!(ec, inv.repo, o, '   ').code == '422'
  viewer = member('Nested Viewer', role: UserRole.find_predefined_viewer_role)
  # a viewer of THIS inventory (the inventory gives the whole team the User role, so a direct assignment overrides it)
  UserAssignment.create!(assignable: inv.repo, user: viewer, team: TEAM, user_role: UserRole.find_predefined_viewer_role, assigned: :manually, assigned_by: U)
  vc = Client.new.sign_in(viewer.email, PASSWORD)
  check 'a viewer cannot add (403)', add!(vc, inv.repo, o, 'Eptesicus fuscus').code == '403' && !fresh(o).repository_list_items.exists?(data: 'Eptesicus fuscus')
  closed = list_col(inv, ['A'])
  check 'a list that is not open refuses (403)', add!(ec, inv.repo, closed, 'B').code == '403' && fresh(closed).repository_list_items.count == 1
  results = pair(-> { add!(Client.new.sign_in(editor.email, PASSWORD), inv.repo, o, 'Lasiurus borealis').code },
                 -> { add!(Client.new.sign_in(U.email, PASSWORD), inv.repo, o, 'lasiurus Borealis').code })
  check 'two people adding the same species at once create ONE option', fresh(o).repository_list_items.where('LOWER(data) = ?', 'lasiurus borealis').count == 1 &&
        results.sort == %w(200 201), results
  full = list_col(inv, Array.new(500) { |i| "Option #{i}" }, open: true)
  over = add!(ec, inv.repo, full, 'Option 500')
  check 'a list with 500 options refuses a 501st (422)', over.code == '422' && fresh(full).repository_list_items.count == 500, [over.code, fresh(full).repository_list_items.count]
  check '… but an existing one is still found', add!(ec, inv.repo, full, 'option 7').code == '200'
  inv.repo.update!(archived: true, archived_by: U, archived_on: Time.current)
  check 'an archived inventory refuses (403)', add!(ec, inv.repo, o, 'Myotis evotis').code == '403'
end

section '5. The item card payload carries the settings (raw labels, add path only when open)' do
  inv = inventory
  t = list_col(inv, ['A & B', 'C'], tree: [{ 'label' => 'G', 'items' => ['A & B'] }])
  o = list_col(inv, ['Myotis lucifugus'], open: true)
  row = item(inv, 1)
  res = WEB.call(:get, "/repositories/#{inv.repo.id}/repository_rows/#{row.id}.json")
  cols = json(res)['custom_columns'] || []
  tc = cols.find { |c| c['id'] == t.id }
  oc = cols.find { |c| c['id'] == o.id }
  check 'grouped column: tree and raw labels ("A & B", not escaped), no add path', tc && tc.dig('list_settings', 'tree') == t.tree &&
        tc.dig('list_settings', 'items').map { |i| i[1] }.include?('A & B') && tc.dig('list_settings', 'add_option_path').nil?, tc&.dig('list_settings')
  check 'open column: open true and the add path', oc && oc.dig('list_settings', 'open') == true && oc.dig('list_settings', 'add_option_path').to_s.end_with?("/list_columns/#{o.id}/options"), oc&.dig('list_settings')
end

section '6. Negative control: without the prune hook, deleting an option would break the next edit' do
  inv = inventory
  c = list_col(inv, OPTS, tree: TREE)
  RepositoryListItem.skip_callback(:destroy, :before, :prune_from_column_tree)
  begin
    fresh(c).repository_list_items.find_by(data: 'lung').destroy!
    col = fresh(c)
    broken = !col.update(name: "#{col.name} x")
  ensure
    RepositoryListItem.set_callback(:destroy, :before, :prune_from_column_tree)
  end
  check 'with the hook removed the column can no longer be edited (so section 3 really tests the hook)', broken, col.errors.full_messages
end

finish!
