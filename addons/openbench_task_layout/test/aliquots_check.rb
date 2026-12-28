# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Make aliquots and the container breakdown (owner 2026-12-28; aliquots.rb): the owner's DPBS example - 10 x 1 L bottles; one bottle
# makes 10 x 100 mL aliquots, another 100 x 10 mL; the stock shows 8 x 1 L bottles, 10 x 100 mL and 100 x 10 mL, never collapsed.
# Run only through .trial/bin/guards.sh.
load File.expand_path('inventory_helpers.rb', __dir__)

A = OpenbenchTaskLayout::Aliquots
def counted_inventory
  inv = inventory
  units = %w(bottle aliquot).to_h { |d| [d, RepositoryStockUnitItem.create!(repository_column: inv.col, data: d, created_by: U, last_modified_by: U)] }
  [inv, units]
end
def make(row, **params) = WEB.call(:post, "/obt/items/#{row.id}/aliquots", params)
def stock_text(row) = RepositoryRow.find(row.id).repository_stock_value&.formatted
def parents(row) = RepositoryRowConnection.where(child_id: row.id).pluck(:parent_id)

section '1. The DPBS example' do
  inv, units = counted_inventory
  product = item(inv, nil, name: uniq('DPBS'))
  lot = item(inv, 10, name: uniq('DPBS lot'), unit: units['bottle'])
  RepositoryRowConnection.create!(parent: product, child: lot, created_by: U, last_modified_by: U)
  res = make(lot, used: 1, count: 10, size: '100', size_unit: 'mL', unit_id: units['aliquot'].id)
  check 'one bottle -> 10 x 100 mL aliquots', res.code == '200', [res.code, res.body[0, 200]]
  big = RepositoryRow.find_by(name: "#{lot.name} - 100 mL aliquot")
  check 'the 100 mL row: 10 aliquot, child of the lot only', big && stock_text(big) == '10.00 aliquot' && parents(big) == [lot.id], big && [stock_text(big), parents(big)]
  res = make(lot, used: 1, count: 100, size: '10', size_unit: 'mL', unit_id: units['aliquot'].id)
  small = RepositoryRow.find_by(name: "#{lot.name} - 10 mL aliquot")
  check 'another bottle -> 100 x 10 mL aliquots in their own row', res.code == '200' && small && stock_text(small) == '100.00 aliquot', [res.code, small && stock_text(small)]
  check 'the lot: 8 bottle left', stock_text(lot) == '8.00 bottle', stock_text(lot)
  card = A.card(RepositoryRow.find(lot.id), U)
  check 'the card shows all three sizes, not collapsed', card[:lines].map { |l| l[:stock] } == ['8 bottle', '10 aliquot', '100 aliquot'], card[:lines].map { |l| [l[:name], l[:stock]] }
  check 'the breakdown is the same on an aliquot row', A.card(RepositoryRow.find(big.id), U)[:lines].map { |l| l[:id] } == card[:lines].map { |l| l[:id] }
  make(lot, used: 1, count: 10, size: '100', size_unit: 'mL', unit_id: units['aliquot'].id)
  check 'the same size again is added to its row (20 aliquot), no new row', stock_text(big) == '20.00 aliquot' &&
        RepositoryRow.where(name: "#{lot.name} - 100 mL aliquot").count == 1 && stock_text(lot) == '7.00 bottle', [stock_text(big), stock_text(lot)]
  check 'both ledgers say where from / where to', RepositoryRow.find(big.id).repository_stock_value.repository_ledger_records.order(:id).last.comment.include?(lot.code) &&
        RepositoryRow.find(lot.id).repository_stock_value.repository_ledger_records.order(:id).last.comment.include?(big.code)
end

section '2. Refusals change nothing' do
  inv, units = counted_inventory
  lot = item(inv, 2, name: uniq('Buffer lot'), unit: units['bottle'])
  before = [stock_text(lot), RepositoryRow.where(repository_id: inv.repo.id).count]
  same = -> { [stock_text(lot), RepositoryRow.where(repository_id: inv.repo.id).count] == before }
  { 'more bottles than in stock' => { used: 3, count: 5, size: '1', size_unit: 'mL', unit_id: units['aliquot'].id },
    'no size' => { used: 1, count: 5, size: '', size_unit: 'mL', unit_id: units['aliquot'].id },
    'an unknown size unit' => { used: 1, count: 5, size: '1', size_unit: 'pint', unit_id: units['aliquot'].id },
    'a measured container unit' => { used: 1, count: 5, size: '1', size_unit: 'mL', unit_id: inv.ml.id },
    'zero aliquots' => { used: 1, count: 0, size: '1', size_unit: 'mL', unit_id: units['aliquot'].id } }.each do |label, params|
    res = make(lot, **params)
    check "refused: #{label}", res.code == '422' && same.call, [res.code, json(res)['obt_message']]
  end
  reader = member('QA Aliquot reader', role: UserRole.find_predefined_viewer_role)
  inv.repo.user_assignments.find_or_create_by!(user: reader) { |a| a.user_role = UserRole.find_predefined_viewer_role; a.assigned_by = U; a.team = TEAM }
  res = Client.new.sign_in(reader.email, PASSWORD).call(:post, "/obt/items/#{lot.id}/aliquots", { used: 1, count: 1, size: '1', size_unit: 'mL', unit_id: units['aliquot'].id })
  check 'someone who may not change stock is refused', res.code.to_i.between?(403, 404) && same.call, res.code
  liquid = item(inv, 500, name: uniq('Media'), unit: inv.ml)
  check 'measured stock without aliquots: no Containers section', A.card(RepositoryRow.find(liquid.id), U).nil?
end

finish!
