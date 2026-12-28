# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Automatic Owner (item_owner.rb): creator / duplicator becomes Owner; imports untouched. Run only through .trial/bin/guards.sh
# (disposable database). Talks HTTP to the running copy (OBT_BASE) and uses the models directly. Any failed assertion => exit 1.
load File.expand_path('inventory_helpers.rb', __dir__)

def owner_column(inv, type = 'RepositoryListValue', name: 'Owner')
  RepositoryColumn.create!(repository: inv.repo, name: name, data_type: type, created_by: U)
end

def owner_of(row, col)
  cell = RepositoryCell.find_by(repository_row_id: row.id, repository_column_id: col.id)
  return unless cell

  cell.value.is_a?(RepositoryListValue) ? cell.value.repository_list_item&.data : cell.value.data
end

def options(col) = RepositoryListItem.where(repository_column_id: col.id).order(:id).pluck(:data)
def web_create(client, inv, name, cells = {}) = client.call(:post, "/repositories/#{inv.repo.id}/repository_rows", { repository_row: { name: name }, repository_cells: cells })
def newest(inv, name) = RepositoryRow.where(repository_id: inv.repo.id, name: name).order(:id).last

mate = member('QA Mate')
MATE = Client.new.sign_in(mate.email, PASSWORD)

section '1. Created in the inventory table' do
  inv = inventory; col = owner_column(inv)
  res = web_create(WEB, inv, 'QA owned 1')
  row = newest(inv, 'QA owned 1')
  check 'creator becomes Owner', res.code == '200' && owner_of(row, col) == U.full_name, [res.code, res.body[0, 200], row && owner_of(row, col)]
  check 'the answer the table draws the new row from shows the Owner', json(res).dig('data', 'attributes', "col_#{col.id}").to_s.include?(U.full_name), res.body[0, 400]
  check 'their name was added to the Owner list once', options(col) == [U.full_name], options(col)
  web_create(WEB, inv, 'QA owned 2')
  check 'a second item reuses the option', options(col) == [U.full_name] && owner_of(newest(inv, 'QA owned 2'), col) == U.full_name
  RepositoryListItem.where(repository_column_id: col.id).update_all(data: "  #{U.full_name.upcase} ")
  web_create(WEB, inv, 'QA owned 3')
  check 'matching ignores case and spaces', options(col).size == 1 && owner_of(newest(inv, 'QA owned 3'), col)&.squish == U.full_name.upcase
  other = RepositoryListItem.create!(repository_column: col, data: 'Someone Else', created_by: U, last_modified_by: U)
  web_create(WEB, inv, 'QA owned 4', { col.id => other.id })
  check 'an Owner picked by the creator is kept', owner_of(newest(inv, 'QA owned 4'), col) == 'Someone Else'
  res = web_create(MATE, inv, 'QA owned 5')
  check 'another member who creates becomes Owner (option added)', res.code == '200' && owner_of(newest(inv, 'QA owned 5'), col) == mate.full_name && options(col).include?(mate.full_name), [res.code, options(col)]
end

section '2. Duplicate' do
  inv = inventory; col = owner_column(inv)
  web_create(WEB, inv, 'QA dup source')
  src = newest(inv, 'QA dup source')
  bare = item(inv, 4, name: 'QA dup bare')
  res = MATE.call(:post, "/repositories/#{inv.repo.id}/copy_records", { selected_rows: [src.id, bare.id] })
  copy, copy2 = newest(inv, 'QA dup source (1)'), newest(inv, 'QA dup bare (1)')
  check 'duplicate answered', res.code == '200', [res.code, res.body[0, 200]]
  check 'the copy belongs to the person duplicating', copy && owner_of(copy, col) == mate.full_name, copy && owner_of(copy, col)
  check 'the original keeps its Owner', owner_of(src, col) == U.full_name
  check 'a copy of an item without Owner also gets one', copy2 && owner_of(copy2, col) == mate.full_name
  check 'the copy keeps its stock', copy2 && amount(copy2) == 4
  check 'one cell per column on the copy', RepositoryCell.where(repository_row_id: copy.id, repository_column_id: col.id).count == 1
  # owner 2026-12-28: a copy keeps the original's parents (another container of the same thing), not its children
  line = item(inv, nil, name: 'QA dup line'); lot = item(inv, 2, name: 'QA dup lot'); vial = item(inv, 1, name: 'QA dup child')
  RepositoryRowConnection.create!(parent: line, child: lot, created_by: U, last_modified_by: U)
  RepositoryRowConnection.create!(parent: lot, child: vial, created_by: U, last_modified_by: U)
  res = MATE.call(:post, "/repositories/#{inv.repo.id}/copy_records", { selected_rows: [lot.id] })
  dup = newest(inv, 'QA dup lot (1)')
  check 'the copy keeps the parent', res.code == '200' && dup && RepositoryRowConnection.where(child_id: dup.id).pluck(:parent_id) == [line.id], dup && RepositoryRowConnection.where(child_id: dup.id).pluck(:parent_id)
  check 'not the children', dup && RepositoryRowConnection.where(parent_id: dup.id).none?
  check 'counts in step', dup && RepositoryRow.find(dup.id).parent_connections_count == 1 && RepositoryRow.find(line.id).child_connections_count == 2
end

section '3. API, import, text column, no Owner column' do
  inv = inventory; col = owner_column(inv)
  res = API.call(:post, "/api/v1/teams/#{TEAM.id}/inventories/#{inv.repo.id}/items", { data: { type: 'inventory_items', attributes: { name: 'QA api item' } } })
  row = newest(inv, 'QA api item')
  check 'API create: creator is Owner', res.code == '201' && owner_of(row, col) == U.full_name, [res.code, res.body[0, 200]]
  check 'API answer shows the Owner cell', json(res)['included'].to_a.any? { |c| c.dig('attributes', 'column_id').to_i == col.id }, res.body[0, 300]

  file = Tempfile.new(['qa', '.csv']); file.write("Name,Owner\nQA imported blank,\nQA imported owned,Somebody\n"); file.close
  sheet = SpreadsheetParser.open_spreadsheet(File.open(file.path))
  RepositoryImportParser::Importer.new(sheet, { '0' => '-1', '1' => col.id.to_s }, U, Repository.find(inv.repo.id), true, true, false).run
  blank, owned = newest(inv, 'QA imported blank'), newest(inv, 'QA imported owned')
  check 'import: blank Owner stays blank', blank && owner_of(blank, col).nil?, blank && owner_of(blank, col)
  check 'import: Owner from the file', owned && owner_of(owned, col) == 'Somebody', owned && owner_of(owned, col)

  tinv = inventory; tcol = owner_column(tinv, 'RepositoryTextValue', name: ' owner ')
  web_create(WEB, tinv, 'QA text owner')
  check 'text Owner column gets the name', owner_of(newest(tinv, 'QA text owner'), tcol) == U.full_name

  ninv = inventory
  res = web_create(WEB, ninv, 'QA no owner column')
  row = newest(ninv, 'QA no owner column')
  check 'inventory without Owner column: item created, no extra cells', res.code == '200' && row && RepositoryCell.where(repository_row_id: row.id).none?
end

section '4. API with cells, two people adding the same name, failures' do
  inv = inventory; col = owner_column(inv)
  picked = RepositoryListItem.create!(repository_column: col, data: 'Picked Person', created_by: U, last_modified_by: U)
  api = ->(name, cells) { API.call(:post, "/api/v1/teams/#{TEAM.id}/inventories/#{inv.repo.id}/items", { data: { type: 'inventory_items', attributes: { name: name } }, included: cells }) }
  res = api.call('QA api picked', [{ type: 'inventory_cells', attributes: { column_id: col.id, value: picked.id } }])
  check 'API with an Owner cell: kept', res.code == '201' && owner_of(newest(inv, 'QA api picked'), col) == 'Picked Person', res.body[0, 200]
  res = api.call('QA api stock', [{ type: 'inventory_cells', attributes: { column_id: inv.col.id, value: { amount: 2, unit_item_id: inv.vial.id } } }])
  row = newest(inv, 'QA api stock')
  check 'API with other cells: creator is Owner, stock saved', res.code == '201' && owner_of(row, col) == U.full_name && amount(row) == 2, res.body[0, 200]

  # the other request's option is committed between our lookup and our create: core's validation says :taken
  $obt_race = 0
  race = Module.new do
    def list_item!(col, name, user)
      if $obt_race.zero?
        $obt_race = 1
        RepositoryListItem.create!(repository_column_id: col.id, data: name, created_by: user, last_modified_by: user)
        bad = RepositoryListItem.new(repository_column_id: col.id, data: name); bad.errors.add(:data, :taken)
        raise ActiveRecord::RecordInvalid, bad
      end
      $obt_race == 2 ? raise(ActiveRecord::RecordInvalid, RepositoryListItem.new) : super
    end
  end
  OpenbenchTaskLayout::ItemOwner.singleton_class.prepend(race)
  mate2 = User.create!(full_name: uniq('QA Racer'), initials: 'QR', email: "qa-r-#{SecureRandom.hex(4)}@example.org", password: PASSWORD, confirmed_at: Time.current, current_team_id: TEAM.id)
  raced = item(inv, 1, name: 'QA raced')
  check 'name added by someone else at the same moment: retried, their option used', OpenbenchTaskLayout::ItemOwner.assign!(raced, mate2) && owner_of(raced, col) == mate2.full_name && options(col).count(mate2.full_name) == 1, [owner_of(raced, col), options(col)]

  $obt_race = 2 # from here every option lookup fails
  # the web server is another process: exercise the service in this one
  svc = RepositoryRows::CreateRepositoryRowService.call(repository: Repository.find(inv.repo.id), user: U, params: { repository_row: { name: 'QA owner fails' } })
  check 'service succeeded and the item exists', svc.succeed? && RepositoryRow.exists?(svc.repository_row.id), svc.errors
  check 'item has no Owner', owner_of(svc.repository_row, col).nil?
  ok = ActiveRecord::Base.transaction do
    OpenbenchTaskLayout::ItemOwner.assign!(item(inv, 1, name: 'QA in tx'), U)
    RepositoryRow.where(repository_id: inv.repo.id).count # the transaction must still be usable
  end
  check 'a failed Owner write leaves the surrounding transaction usable', ok.to_i >= 2
  $obt_race = 3 # stub off
end

finish!
