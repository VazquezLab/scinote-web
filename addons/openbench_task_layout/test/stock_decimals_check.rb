# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Stock precision (owner decision 2026-12-27): every stock amount up to 8 decimals in every inventory, exact; the column's decimals
# setting is how many are always shown. Run only through .trial/bin/guards.sh.
load File.expand_path('inventory_helpers.rb', __dir__)

def b62(row) = row.id.base62_encode
def text(row) = RepositoryRow.find(row.id).repository_stock_value.formatted
def exact(row) = value(row).amount.to_s('F')
def message(res) = json(res)['message'] || json(res)['obt_message']

INV = inventory # Stock column with 2 decimals, units vial and mL

section '1. Shown: at least the column decimals, every significant digit up to 8' do
  f = ->(v, d) { RepositoryStockValue.format_amount(BigDecimal(v), d) }
  check 'with 2: 10.5 -> 10.50', f.('10.5', 2) == '10.50'
  check 'with 2: 0.0012 -> 0.0012', f.('0.0012', 2) == '0.0012'
  check 'with 2: 4997.6 -> 4997.60', f.('4997.6', 2) == '4997.60'
  check 'with 0: 5 -> 5, 0.00000001 -> 0.00000001 (no exponent)', f.('5', 0) == '5' && f.('0.00000001', 0) == '0.00000001'
  check 'no "-0", no thousands separator', f.('-0.000', 2) == '0.00' && f.('1234567.5', 2) == '1234567.50'
  check 'an older value with 9 decimals is shown with 8', f.('0.123456789', 2) == '0.12345679'
end

section '2. Record use of 0.0012 mg in a 2-decimal inventory' do
  t = task; row = item(INV, 5, unit: INV.ml)
  res = WEB.call(:post, "/obt/tasks/#{t.id}/uses", { uuid: SecureRandom.uuid, item: b62(row), amount: '0.0012', outside: 0 })
  check 'saved', res.code == '200', [res.code, res.body[0, 200]]
  check 'stock is exactly 4.9988', exact(row) == '4.9988', exact(row)
  check 'shown as 4.9988 mL (not 5.00)', text(row) == '4.9988 mL', text(row)
  check 'the task total is exactly 0.0012', link(t, row).stock_consumption.to_s('F') == '0.0012', link(t, row)&.stock_consumption
  res = WEB.call(:post, "/obt/tasks/#{t.id}/uses", { uuid: SecureRandom.uuid, item: b62(row), amount: '0.000000001', outside: 0 })
  check '9 decimals refused with the precision message, stock unchanged', res.code == '422' && message(res).to_s.include?('at most 8 decimals') && exact(row) == '4.9988',
        [res.code, message(res)]
end

section '3. Stock dialog (core): set, add, threshold' do
  row = item(INV, 10, unit: INV.ml); url = stock_url(INV, row)
  res = web_stock(url, INV, '0.12345678', unit: INV.ml)
  check 'set 0.12345678 saved exactly', res.code == '200' && exact(row) == '0.12345678', [res.code, exact(row), res.body[0, 150]]
  res = web_stock(stock_url(INV, row), INV, '0.123456789', unit: INV.ml)
  check 'set with 9 decimals refused with the message, nothing saved', res.code == '422' && message(res).to_s.include?('at most 8 decimals') && exact(row) == '0.12345678',
        [res.code, message(res)]
  res = WEB.call(:post, stock_url(INV, row), { repository_stock_value: { amount: '0.12345679', unit_item_id: INV.ml.id, comment: '' },
                                               operator: 'add', change_amount: '0.00000001' })
  check 'add 0.00000001 saved', res.code == '200' && exact(row) == '0.12345679', [res.code, exact(row)]
  res = web_stock(stock_url(INV, row), INV, '0.12345679', unit: INV.ml, low_stock_threshold: '0.000000001')
  check 'a threshold with 9 decimals refused', res.code == '422', res.code
  # an older stock with 9 decimals (from before this rule) can still be changed by an allowed amount
  RepositoryStockValue.where(id: value(row).id).update_all(amount: BigDecimal('0.123456789'))
  res = WEB.call(:post, stock_url(INV, row), { repository_stock_value: { amount: '1.123456789', unit_item_id: INV.ml.id, comment: '' },
                                               operator: 'add', change_amount: '1' })
  check 'adding 1 to an older 9-decimal stock is allowed (only typed amounts are checked)', res.code == '200' && exact(row) == '1.123456789', [res.code, exact(row), message(res)]
end

section '4. Task consumption (core)' do
  t = task; row = item(INV, 1, unit: INV.ml); assign(t, row)
  url = consume_url(t, INV, row)
  res = web_consume(url, '0.0012')
  check 'consume 0.0012 saved', res.code == '200' && link(t, row).stock_consumption.to_s('F') == '0.0012' && exact(row) == '0.9988', [res.code, exact(row), res.body[0, 150]]
  modal = json(WEB.call(:get, "/modules/#{t.id}/repositories/#{INV.repo.id}/consume_modal?row_id=#{row.id}"))
  check 'the dialog gets the exact total and 8 input decimals', modal['stock_consumption'].to_s == '0.0012' && modal['input_decimals'] == 8, modal.slice('stock_consumption', 'input_decimals', 'decimals')
  res = web_consume(consume_url(t, INV, row), '0.000000001') # a fresh form (the URL carries the stock revision)
  check 'a total with 9 decimals refused with the message', res.code == '422' && message(res).to_s.include?('at most 8 decimals') && exact(row) == '0.9988', [res.code, message(res)]
end

section '5. Import reads up to 8 decimals' do
  st = OpenbenchTaskLayout::InventoryImport::StockText
  check '0.0012 mL parsed exactly', st.parse('0.0012 mL')&.first == BigDecimal('0.0012'), st.parse('0.0012 mL')
  check '1.5E-8 mL refused (9 decimals after the exponent)', st.parse('1.5E-8 mL').nil?, st.parse('1.5E-8 mL')
  check '1E-8 mL parsed', st.parse('1E-8 mL')&.first == BigDecimal('0.00000001')
end

finish!
