# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Inventory column descriptions and "wrap long values" (core change, owner 2026-12-29; plan .trial/plans/column-headers/plan-v3.md):
# stored as top-level description / wrap in repository_columns.metadata, validated in the model (plain text <= 500; wrap a boolean),
# written through every column writer WITHOUT wiping other settings (the model merges metadata), and visible to every inventory reader.
# Requests go through SciNote's own routes as the Manage columns dialog sends them. Run only through .trial/bin/guards.sh.
load File.expand_path('inventory_helpers.rb', __dir__)

def base(repo) = "/repositories/#{repo.id}/repository_columns"
def col!(repo, type, attrs) = WEB.call(:post, "#{base(repo)}/#{type}_columns", { repository_column: attrs })
def upd!(repo, type, column, attrs) = WEB.call(:patch, "#{base(repo)}/#{type}_columns/#{column.id}", { repository_column: attrs })
def fresh(column) = RepositoryColumn.find(column.id)
def find_col(repo, name) = repo.repository_columns.find_by(name: name)
DESC = 'Species as identified in the field; confirmed species go in Notes until checked.'

section '1. Create with description and wrap (every type the dialog makes)' do
  inv = inventory
  res = col!(inv.repo, 'text', { name: 'Notes text', column_type: 'RepositoryTextValue', description: DESC, wrap: true })
  c = find_col(inv.repo, 'Notes text')
  check 'text column created with description and wrap (true boolean)', res.code.to_i < 300 && c.description == DESC && c.metadata['wrap'] == true, [res.code, c&.metadata]
  col!(inv.repo, 'list', { name: 'Species', column_type: 'RepositoryListValue', metadata: { delimiter: 'auto' },
                           repository_list_items_attributes: [{ data: 'Myotis lucifugus' }, { data: 'Other' }], description: DESC, wrap: 'true' })
  l = find_col(inv.repo, 'Species')
  check 'list column: description, wrap, delimiter and options all stored', l.description == DESC && l.metadata['wrap'] == true &&
        l.metadata['delimiter'] == 'auto' && l.repository_list_items.pluck(:data).sort == ['Myotis lucifugus', 'Other'], l&.metadata
  col!(inv.repo, 'number', { name: 'Weight_g', column_type: 'RepositoryNumberValue', metadata: { decimals: 1 }, wrap: false })
  n = find_col(inv.repo, 'Weight_g')
  check 'number column: wrap false stored as false, no description', n.metadata['wrap'] == false && n.description.nil? && n.metadata['decimals'].to_i == 1, n&.metadata
end

section '2. A description edit keeps every other setting, and a settings edit keeps the description' do
  inv = inventory
  col!(inv.repo, 'number', { name: 'Conc', column_type: 'RepositoryNumberValue', metadata: { decimals: 3 } })
  n = find_col(inv.repo, 'Conc')
  upd!(inv.repo, 'number', n, { name: 'Conc', description: 'ng/uL by Qubit' })
  check 'number: description added, decimals kept', fresh(n).metadata['decimals'].to_i == 3 && fresh(n).description == 'ng/uL by Qubit', fresh(n).metadata
  upd!(inv.repo, 'number', n, { name: 'Conc', metadata: { decimals: 1 } })
  check 'number: decimals changed, description kept', fresh(n).metadata['decimals'].to_i == 1 && fresh(n).description == 'ng/uL by Qubit', fresh(n).metadata

  col!(inv.repo, 'list', { name: 'Status', column_type: 'RepositoryListValue', metadata: { delimiter: 'comma' },
                           repository_list_items_attributes: [{ data: 'Available' }, { data: 'Hold' }] })
  l = find_col(inv.repo, 'Status')
  upd!(inv.repo, 'list', l, { name: 'Status', description: 'Hold = do not use', wrap: true,
                              repository_list_items_attributes: [{ data: 'Available' }, { data: 'Hold' }] })
  check 'list: description + wrap added, delimiter and options kept', fresh(l).metadata['delimiter'] == 'comma' && fresh(l).description == 'Hold = do not use' &&
        fresh(l).metadata['wrap'] == true && fresh(l).repository_list_items.pluck(:data).sort == %w(Available Hold), fresh(l).metadata
  upd!(inv.repo, 'list', l, { name: 'Status', repository_list_items_attributes: [{ data: 'Available' }, { data: 'Hold' }, { data: 'Closed' }] })
  check 'list: options edited, description and wrap kept', fresh(l).description == 'Hold = do not use' && fresh(l).metadata['wrap'] == true &&
        fresh(l).repository_list_items.count == 3, fresh(l).metadata

  col!(inv.repo, 'checklist', { name: 'Checks', column_type: 'RepositoryChecklistValue', metadata: { delimiter: 'auto' },
                                repository_checklist_items_attributes: [{ data: 'A' }, { data: 'B' }] })
  k = find_col(inv.repo, 'Checks')
  upd!(inv.repo, 'checklist', k, { name: 'Checks', description: 'QC done', repository_checklist_items_attributes: [{ data: 'A' }, { data: 'B' }] })
  check 'checklist: description added, delimiter and items kept', fresh(k).description == 'QC done' && fresh(k).metadata['delimiter'] == 'auto' &&
        fresh(k).repository_checklist_items.count == 2, fresh(k).metadata

  s = inv.col # the inventory's stock column (decimals '2', units vial + mL)
  upd!(inv.repo, 'stock', s, { name: 'Stock', description: 'Vials in boxes', metadata: { decimals: 2 },
                               repository_stock_unit_items_attributes: [{ data: 'vial' }, { data: 'mL' }] })
  check 'stock: description added, decimals and units kept', fresh(s).description == 'Vials in boxes' && fresh(s).metadata['decimals'].to_i == 2 &&
        fresh(s).repository_stock_unit_items.pluck(:data).sort == %w(mL vial), fresh(s).metadata

  col!(inv.repo, 'date_time', { name: 'Expires', column_type: 'RepositoryDateValue', reminder_value: '30', reminder_unit: '86400', reminder_message: 'soon' })
  d = find_col(inv.repo, 'Expires')
  upd!(inv.repo, 'date_time', d, { name: 'Expires', description: 'Vendor expiry date', reminder_value: '30', reminder_unit: '86400', reminder_message: 'soon' })
  check 'date: description added, reminder kept', fresh(d).description == 'Vendor expiry date' && fresh(d).reminder_value.to_s == '30' &&
        fresh(d).reminder_unit.to_s == '86400', fresh(d).metadata
  upd!(inv.repo, 'date_time', d, { name: 'Expires', reminder_value: '7', reminder_unit: '86400', reminder_message: 'soon' })
  check 'date: reminder changed, description kept', fresh(d).description == 'Vendor expiry date' && fresh(d).reminder_value.to_s == '7', fresh(d).metadata

  # the v1 API and any other writer assign metadata wholesale: the model merges it
  t = RepositoryColumn.create!(repository: inv.repo, name: 'API col', data_type: 'RepositoryNumberValue', created_by: U, metadata: { decimals: '4', description: 'kept' })
  t.update!(metadata: { decimals: '1' })
  check 'a wholesale metadata write (v1 API style) keeps the description', fresh(t).metadata['decimals'] == '1' && fresh(t).description == 'kept', fresh(t).metadata
  t.update!(metadata: { description: nil })
  check 'sending a key as nil removes it (the only way to delete a setting)', !fresh(t).metadata.key?('description') && fresh(t).metadata['decimals'] == '1', fresh(t).metadata
end

section '3. Validation: plain text up to 500 characters; a refused edit changes nothing' do
  inv = inventory
  col!(inv.repo, 'text', { name: 'Long', column_type: 'RepositoryTextValue', description: 'x' * 500 })
  check '500 characters accepted', find_col(inv.repo, 'Long')&.description&.length == 500
  c = find_col(inv.repo, 'Long')
  res = upd!(inv.repo, 'text', c, { name: 'Renamed', description: 'y' * 501 })
  check '501 characters refused, name and description unchanged', res.code.to_i >= 400 && fresh(c).name == 'Long' && fresh(c).description == 'x' * 500, [res.code, res.body[0, 200]]
  bad = RepositoryColumn.new(repository: inv.repo, name: 'Bad', data_type: 'RepositoryTextValue', created_by: U, metadata: { description: { 'a' => 1 } })
  check 'a non-string description is invalid', !bad.valid? && bad.errors[:description].any?, bad.errors.full_messages
  markup = '<script>alert(1)</script> & <b>bold</b>'
  col!(inv.repo, 'text', { name: 'Markup', column_type: 'RepositoryTextValue', description: markup })
  check 'markup is stored as typed (shown as text by the table, never as HTML)', find_col(inv.repo, 'Markup')&.description == markup
end

section '4. Every inventory reader sees descriptions; only managers can change them' do
  inv = inventory
  col!(inv.repo, 'text', { name: 'Site', column_type: 'RepositoryTextValue', description: 'Field site code', wrap: true })
  c = find_col(inv.repo, 'Site')
  viewer = member('QA Column Viewer', role: UserRole.find_predefined_viewer_role)
  inv.repo.team_assignments.find_by(team: TEAM)&.destroy!
  UserAssignment.create!(assignable: inv.repo, user: viewer, team: TEAM, user_role: UserRole.find_predefined_viewer_role, assigned: :manually, assigned_by: U)
  vc = Client.new.sign_in(viewer.email, PASSWORD)
  data = json(vc.call(:get, "#{base(inv.repo)}/index_new"))['data'] || []
  site = data.detect { |d| d.dig('attributes', 'name') == 'Site' }
  check 'a read-only member gets the description and wrap in the column list', site&.dig('attributes', 'metadata', 'description') == 'Field site code' &&
        site&.dig('attributes', 'metadata', 'wrap') == true, site
  res = vc.call(:patch, "#{base(inv.repo)}/text_columns/#{c.id}", { repository_column: { name: 'Site', description: 'changed' } })
  check 'a read-only member cannot change it', res.code.to_i >= 400 && fresh(c).description == 'Field site code', res.code
  outsider = member('QA Column Outsider', team: Team.create!(name: uniq('Other team'), created_by: U))
  oc = Client.new.sign_in(outsider.email, PASSWORD)
  check 'a non-member cannot read the column list', oc.call(:get, "#{base(inv.repo)}/index_new").code.to_i >= 400
end

section '5. Negative control: without the model merge, a decimals edit would wipe the description' do
  inv = inventory
  t = RepositoryColumn.create!(repository: inv.repo, name: 'Control', data_type: 'RepositoryNumberValue', created_by: U, metadata: { decimals: '2', description: 'kept' })
  original = RepositoryColumn.instance_method(:metadata=)
  RepositoryColumn.class_eval { define_method(:metadata=) { |v| write_attribute(:metadata, v.respond_to?(:to_unsafe_h) ? v.to_unsafe_h : v.to_h) } }
  t.reload.update!(metadata: { decimals: '1' })
  wiped = fresh(t).description.nil?
  RepositoryColumn.class_eval { define_method(:metadata=, original) }
  check 'the replace-style writer loses the description (so section 2 really tests the merge)', wiped, fresh(t).metadata
end

section '6. Minimum width: create, edit, clear, range, merged both ways' do
  inv = inventory
  col!(inv.repo, 'text', { name: 'Notes', column_type: 'RepositoryTextValue', width: '400', description: 'Free text' })
  c = find_col(inv.repo, 'Notes')
  check 'created with a width (stored as an Integer)', c.metadata['width'] == 400, c&.metadata
  upd!(inv.repo, 'text', c, { name: 'Notes', width: '450' })
  check 'edited, description kept', fresh(c).metadata['width'] == 450 && fresh(c).description == 'Free text', fresh(c).metadata
  upd!(inv.repo, 'text', c, { name: 'Notes', description: 'Changed' })
  check 'a description edit keeps the width', fresh(c).metadata['width'] == 450 && fresh(c).description == 'Changed', fresh(c).metadata
  upd!(inv.repo, 'text', c, { name: 'Notes', width: '' })
  check 'an empty width clears it', !fresh(c).metadata.key?('width') && fresh(c).description == 'Changed', fresh(c).metadata
  [['59', 'below 60'], ['1201', 'above 1200'], ['wide', 'not a number'], ['40.5', 'not whole']].each do |value, why|
    res = upd!(inv.repo, 'text', c, { name: 'Notes', width: value })
    check "width #{value} refused (#{why}), column unchanged", res.code.to_i >= 400 && !fresh(c).metadata.key?('width'), [res.code, fresh(c).metadata]
  end
  col!(inv.repo, 'number', { name: 'Conc', column_type: 'RepositoryNumberValue', metadata: { decimals: 2 }, width: 60 })
  n = find_col(inv.repo, 'Conc')
  upd!(inv.repo, 'number', n, { name: 'Conc', metadata: { decimals: 3 } })
  check 'boundary 60 accepted, and a decimals edit keeps it', fresh(n).metadata['width'] == 60 && fresh(n).metadata['decimals'].to_i == 3, fresh(n).metadata
  upd!(inv.repo, 'number', n, { name: 'Conc', metadata: { decimals: 3 }, width: '1200' })
  check 'boundary 1200 accepted', fresh(n).metadata['width'] == 1200, fresh(n).metadata
end

finish!
