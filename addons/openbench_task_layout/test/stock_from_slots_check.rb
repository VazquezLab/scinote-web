# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Stock follows the box slots (owner 2026-12-28; stock_from_slots.rb): placements raise a counted item's stock to its filled slots
# (minus open "slot not known" vials), removals never lower it, moves and the add-on's own uses never double count, an item without
# stock gets one, measured units are untouched. Placements go through SciNote's own requests, as the box UI sends them.
# Run only through .trial/bin/guards.sh.
load File.expand_path('inventory_helpers.rb', __dir__)

S = OpenbenchTaskLayout::ItemUses
SLRR = StorageLocationRepositoryRow
def b62(row) = row.id.base62_encode
def grid_box(name = uniq('Box')) = StorageLocation.create!(name: name, team: TEAM, created_by: U, container: true, metadata: { display_type: 'grid', dimensions: [10, 10] })
def base(box) = "/storage_locations/#{box.id}/storage_location_repository_rows"
def assign(box, row, *positions) = WEB.call(:post, base(box), { storage_location_id: box.id, repository_row_id: row.id, positions: positions })
def place_at(box, row, pos) = SLRR.kept.find_by(storage_location_id: box.id, repository_row_id: row.id) && SLRR.kept.where(storage_location_id: box.id, repository_row_id: row.id).find { |p| p.metadata['position'] == pos }
def unassign(box, place) = WEB.call(:delete, "#{base(box)}/#{place.id}", { storage_location_id: box.id, repository_row_id: place.repository_row_id })
def stock(row) = RepositoryRow.find(row.id).repository_stock_value
def amount_of(row) = stock(row)&.amount
def last_comment(row) = stock(row)&.repository_ledger_records&.order(:id)&.last&.comment.to_s
def record_use(tsk, row, **extra) = WEB.call(:post, "/obt/tasks/#{tsk.id}/uses", { uuid: SecureRandom.uuid, item: b62(row), amount: '1', outside: 0 }.merge(extra))
def tube_inventory
  inv = inventory
  tube = RepositoryStockUnitItem.create!(repository_column: inv.col, data: 'tube', created_by: U, last_modified_by: U)
  [inv, tube]
end

section '1. Placing raises the stock to the filled slots (Sonnet\'s 4th tube)' do
  inv, tube = tube_inventory; bx = grid_box
  row = item(inv, 3, unit: tube)
  [[1, 1], [1, 2], [1, 3]].each { |pos| assign(bx, row, pos) }
  check 'three tubes in stock, three slots: unchanged', amount_of(row) == 3, amount_of(row)
  res = assign(bx, row, [1, 4])
  check 'a 4th slot raises the stock to 4', res.code == '200' && amount_of(row) == 4, [res.code, amount_of(row), res.body[0, 120]]
  check 'the history says why', last_comment(row).include?('Raised to 4 tube to match the filled box slots'), last_comment(row)
  ok = item(inv, 5, unit: tube); [[2, 1], [2, 2]].each { |pos| assign(bx, ok, pos) }
  check 'boxing tubes already counted changes nothing (5 in stock, 2 slots)', amount_of(ok) == 5, amount_of(ok)
end

section '2. Removing and moving never lower or double count' do
  inv, tube = tube_inventory; bx = grid_box; bx2 = grid_box
  row = item(inv, 2, unit: tube); assign(bx, row, [1, 1]); assign(bx, row, [1, 2])
  res = unassign(bx, place_at(bx, row, [1, 1]))
  check 'unassign by hand: stock unchanged (may be on the bench)', res.code == '200' && amount_of(row) == 2, [res.code, amount_of(row)]
  pl = place_at(bx, row, [1, 2])
  res = WEB.call(:post, "#{base(bx2)}/#{pl.id}/move", { storage_location_id: bx2.id, repository_row_id: row.id, positions: [[5, 5]] }) # the target box in the address, as the UI sends it
  check 'move to another box: stock unchanged, placement moved', res.code == '200' && amount_of(row) == 2 && SLRR.kept.where(repository_row_id: row.id).pluck(:storage_location_id) == [bx2.id],
        [res.code, amount_of(row), SLRR.kept.where(repository_row_id: row.id).map { |p| [p.storage_location_id, p.metadata['position']] }, [bx.id, bx2.id]]
end

section '3. The add-on\'s own Record use and Undo stay as they were' do
  inv, tube = tube_inventory; bx = grid_box; t = task
  row = item(inv, 3, unit: tube); [[1, 1], [1, 2], [1, 3]].each { |pos| assign(bx, row, pos) }
  pl = place_at(bx, row, [1, 1])
  res = record_use(t, row, outside: 0, slots: [S.slot_key(pl)])
  check 'Record use from a slot: stock 2, slot freed, not raised back', res.code == '200' && amount_of(row) == 2 && SLRR.kept.where(repository_row_id: row.id).count == 2, [res.code, amount_of(row), res.body[0, 160]]
  use = json(res)['id']
  res = WEB.call(:post, "/obt/uses/#{use}/undo", { reason: 'mistake', slots: [{ location_id: bx.id, position: [1, 1] }] })
  check 'Undo back into its slot: stock 3, three slots (no double count)', res.code == '200' && amount_of(row) == 3 && SLRR.kept.where(repository_row_id: row.id).count == 3, [res.code, amount_of(row)]
end

section '4. "Slot not known" vials are not counted back' do
  inv, tube = tube_inventory; bx = grid_box; t = task
  row = item(inv, 3, unit: tube); [[1, 1], [1, 2], [1, 3]].each { |pos| assign(bx, row, pos) }
  res = record_use(t, row, outside: 0, unknown: 1)
  check 'a use with slot not known: stock 2, three slots still filled', res.code == '200' && amount_of(row) == 2, [res.code, amount_of(row), res.body[0, 160]]
  assign(bx, row, [1, 4])
  check 'a new tube placed: stock 3 (4 slots minus the open unknown one), not 4', amount_of(row) == 3, amount_of(row)
  unassign(bx, place_at(bx, row, [1, 1]))
  check 'removing a tube by hand resolves the unknown slot (stock unchanged)', amount_of(row) == 3 && OpenbenchTaskLayout::StockFromSlots.open_unknown(row.id).zero?,
        [amount_of(row), OpenbenchTaskLayout::StockFromSlots.open_unknown(row.id)]
end

section '5. No stock yet, measured units, archived' do
  inv, tube = tube_inventory; bx = grid_box
  item(inv, 4, unit: tube); item(inv, 2, unit: tube)   # tubes are this inventory's most used counted unit
  fresh = item(inv, nil)
  assign(bx, fresh, [3, 1]); assign(bx, fresh, [3, 2])
  check 'an item without stock gets 2 tube', stock(fresh)&.amount == 2 && stock(fresh)&.repository_stock_unit_item&.data == 'tube',
        [stock(fresh)&.amount, stock(fresh)&.repository_stock_unit_item&.data]
  liquid = item(inv, 100, unit: inv.ml); assign(bx, liquid, [4, 1]); assign(bx, liquid, [4, 2])
  check 'a measured unit (mL) is untouched', amount_of(liquid) == 100, amount_of(liquid)
end

section '6. Box import adds slots like Assign' do
  inv, tube = tube_inventory; bx = grid_box
  row = item(inv, 1, unit: tube); assign(bx, row, [1, 1])
  file = Tempfile.new(['box', '.csv']); file.write("Box position,Item ID\nA1,#{row.code}\nB1,#{row.code}\nC1,#{row.code}\n"); file.close
  result = StorageLocations::ImportService.new(bx, File.open(file.path), U).import_items
  wait_for(10) { amount_of(row) == 3 }
  check 'an import with three slots of a 1-tube item raises it to 3', result[:status] == :ok && amount_of(row) == 3, [result, amount_of(row)]
ensure
  file&.unlink
end

finish!
