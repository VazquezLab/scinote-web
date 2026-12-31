# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Server-side column formulas. Run in a disposable database (never the dev one you care about: everything is rolled back):
#   .trial/bin/app.sh bin/rails runner addons/openbench_task_layout/test/table_formulas_check.rb
F = OpenbenchTaskLayout::TableFormulas
$failures = 0
def check(name, ok, detail = nil)
  return puts("ok   #{name}") if ok

  $failures += 1
  puts "FAIL #{name} #{detail.inspect[0, 600]}"
end

u = User.find_by!(email: 'admin@example.org')
team = u.teams.first
formulas = ->(columns, header_row = 0) { { 'obtFormulas' => { 'v' => 1, 'headerRow' => header_row, 'columns' => columns } } }
rows = ->(t) { JSON.parse(t.reload.contents_utf_8)['data'] }

r = F.check(contents: { data: [%w(MW Vol Mass), ['58.44', '10', '']] }, metadata: formulas.call('Mass' => '[MW] * [Vol]'))
check 'check only: values, cells, no errors', r.errors.empty? && r.data[1] == %w(58.44 10 584.4) &&
  r.metadata['cells'].any? { |c| c['readOnly'] && c['calculated'] == '584.4' && c['className'] == 'obt-computed' }, r.to_a
r = F.check(contents: { data: [%w(a b), ['1', '']] }, metadata: formulas.call('b' => '[zz] +'))
check 'check only: bad stored formula is an error', r.errors.size == 1, r.errors
r = F.check(contents: { data: [%w(a b), ['1', '']] }, metadata: formulas.call('b' => '[zz]'))
check 'check only: unknown column is a warning', r.errors.empty? && r.warnings.first.to_s.include?('#REF') && r.data[1] == ['1', '#REF'], r.to_a
r = F.check(contents: { data: [['a', 'b := [a]*'], ['1', '']] })
check 'check only: unreadable shorthand stays text', r.errors.empty? && r.data[0][1] == 'b := [a]*' && r.warnings.any?, r.to_a

ActiveRecord::Base.transaction do
  make = lambda do |data, meta = {}|
    Table.create!(name: 'f', contents: { data: data }.to_json, metadata: meta, created_by: u, team: team)
  end
  save = lambda do |t, data, meta = nil|
    t.assign_attributes(contents: { data: data }.to_json)
    t.metadata = meta if meta
    t.save!
    t
  end

  t = make.call([['MW', 'Vol', 'Mass := [MW] * [Vol]'], ['58.44', '10', ''], ['', '', '']])
  check 'shorthand on create', rows.call(t) == [%w(MW Vol Mass), %w(58.44 10 584.4), ['', '', '']] &&
    t.metadata.dig('obtFormulas', 'columns') == { 'Mass' => '[MW] * [Vol]' }, [rows.call(t), t.metadata]
  head = t.metadata['cells'].find { |c| c['row'].zero? && c['col'] == 2 }
  check 'header cell meta', head['obtExpr'] == '[MW] * [Vol]' && head['className'] == 'obt-formula-head', head

  save.call(t, [%w(MW Vol Mass), %w(58.44 10 999), %w(2 3 7)])
  check 'typed values are overwritten, new rows computed', rows.call(t).drop(1).map(&:last) == %w(584.4 6), rows.call(t)

  save.call(t, [%w(MW Vol Mass), %w(58.44 10 999), %w(2 3 7)], { 'cells' => [{ 'row' => 1, 'col' => 0, 'className' => 'htRight' }] })
  check 'metadata without obtFormulas keeps it, keeps alignment', t.metadata.dig('obtFormulas', 'columns', 'Mass') &&
    t.metadata['cells'].any? { |c| c['className'] == 'htRight' }, t.metadata

  save.call(t, [['Molar mass', 'Vol', 'Mass'], %w(2 3 0), ['', '', '']])
  check 'renaming a referenced column renames the reference', t.metadata.dig('obtFormulas', 'columns', 'Mass') == '[Molar mass] * [Vol]' &&
    rows.call(t)[1][2] == '6', [t.metadata, rows.call(t)]
  save.call(t, [['Molar mass', 'Vol', 'Grams'], %w(2 3 6), ['', '', '']])
  check 'renaming the formula column renames the key', t.metadata.dig('obtFormulas', 'columns').keys == ['Grams'], t.metadata
  save.call(t, [['', '', ''], ['Molar mass', 'Vol', 'Grams'], %w(2 4 6), ['', '', '']])
  check 'row inserted above moves headerRow', t.metadata.dig('obtFormulas', 'headerRow') == 1 && rows.call(t)[2][2] == '8', [t.metadata, rows.call(t)]
  check 'cell locks follow', t.metadata['cells'].select { |c| c['readOnly'] }.map { |c| [c['row'], c['col']] } == [[2, 2], [3, 2]], t.metadata['cells']

  t.assign_attributes(contents: { data: [['', '', ''], %w(2 4 8), ['', '', ''], ['', '', '']] }.to_json)
  check 'removing the header row is refused', !t.save && t.errors.full_messages.to_sentence.include?('header row'), t.errors.full_messages
  t.reload

  save.call(t, [['', ''], ['Molar mass', 'Vol'], %w(2 4), ['', '']])
  check 'deleting the formula column drops it', t.metadata.dig('obtFormulas', 'columns') == {} && t.metadata['cells'].none? { |c| c['readOnly'] }, t.metadata

  t = make.call([%w(a b), ['2', '']], formulas.call('b' => '[a] * 2'))
  save.call(t, [%w(a b), %w(2 4), ['5', '']])
  save.call(t, [['a', 'b := [a] * 3'], %w(2 4), %w(5 10)])
  check 'shorthand replaces a formula', rows.call(t).drop(1).map(&:last) == %w(6 15), rows.call(t)
  t.assign_attributes(contents: { data: [['a', 'b := [a] *'], %w(2 6)] }.to_json)
  check 'broken replacement is refused', !t.save, rows.call(t)
  t.reload
  save.call(t, [['a', 'b :='], %w(2 6), %w(5 15)])
  check 'removal keeps the values', rows.call(t) == [%w(a b), %w(2 6), %w(5 15)] && t.metadata.dig('obtFormulas', 'columns') == {} &&
    t.metadata['cells'].none? { |c| c['readOnly'] || c['calculated'] }, [rows.call(t), t.metadata]
  save.call(t, [%w(a b), %w(3 6), %w(5 15)])
  check 'and stays removed', rows.call(t)[1] == %w(3 6), rows.call(t)

  t = make.call([%w(a b), ['1', 'kept']])
  save.call(t, [['a', 'b := [a]'], %w(1 kept)])
  check 'shorthand over a filled column stays text', rows.call(t)[0][1] == 'b := [a]' && !t.metadata['obtFormulas'], [rows.call(t), t.metadata]

  t = make.call([['=1+1', 'n'], ['=2*2', '']], { 'cells' => [{ 'row' => 0, 'col' => 0, 'calculated' => 2 }] })
  check 'no formulas: per-cell = untouched', rows.call(t) == [['=1+1', 'n'], ['=2*2', '']] && t.metadata.keys == ['cells'], t.metadata
  t = make.call([%w(a b), ['=2*2', ''], ['=1', '']], formulas.call('b' => '[a] + 1').merge('cells' => [{ 'row' => 1, 'col' => 0, 'calculated' => 4 }]))
  check 'per-cell = input: calculated, else #VALUE', rows.call(t).drop(1).map(&:last) == %w(5 #VALUE), rows.call(t)

  meta = formulas.call('b' => '[a]').merge('cells' => [{ 'row' => 1, 'col' => 0, 'calculated' => 4 }])
  t = make.call([%w(a b), ['=2*2', '']], meta)
  save.call(t, [%w(a b), %w(7 4)])
  check 'stale calculated of a former = cell is dropped', t.metadata['cells'].none? { |c| c['col'].zero? && c['calculated'] } && rows.call(t)[1] == %w(7 7), t.metadata['cells']

  t = make.call([%w(a b), ['1', '']], formulas.call('b' => '[a] * 2').merge('plateTemplate' => false))
  check 'plateTemplate false is not a well plate', rows.call(t)[1] == %w(1 2), rows.call(t)
  plate = Table.new(name: 'p', contents: { data: [%w(a b), ['1', '']] }.to_json, metadata: formulas.call('b' => '[a]').merge('plateTemplate' => true), team: team)
  check 'well plate formulas refused', !plate.save, plate.errors.full_messages

  ENV['OBT_NODE_BIN'] = '/nonexistent'
  broken = Table.new(name: 'x', contents: { data: [%w(a b), ['1', '']] }.to_json, metadata: formulas.call('b' => '[a]'), team: team)
  check 'evaluator missing: invalid, nothing stored', !broken.save && broken.errors.full_messages.to_sentence.include?('could not be calculated'), broken.errors.full_messages
  ENV['OBT_NODE_BIN'] = '/bin/cat'
  check 'evaluator garbage: invalid', !broken.tap(&:valid?).errors.empty?, broken.errors.full_messages
  slow = Rails.root.join('tmp/obt-slow-node').to_s
  File.write(slow, "#!/bin/sh\nsleep 20\n", perm: 0o755)
  ENV['OBT_NODE_BIN'] = slow
  started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  check 'evaluator timeout: invalid', !broken.valid? && Process.clock_gettime(Process::CLOCK_MONOTONIC) - started < 8
  File.delete(slow)
  ENV.delete('OBT_NODE_BIN')

  two = { 'Total' => '[Val] * 2' }
  t = make.call([%w(Sample Val Total), ['Total', '10', '']], formulas.call(two))
  save.call(t, [%w(Sample Val Double), %w(Total 10 20)])
  check 'rename while a data cell reads like the old name', t.metadata.dig('obtFormulas', 'columns') == { 'Double' => '[Val] * 2' } &&
    t.metadata.dig('obtFormulas', 'headerRow').zero? && rows.call(t)[1] == %w(Total 10 20), [rows.call(t), t.metadata]
  t = make.call([%w(Sample Val Total), ['Total', '10', '']], formulas.call(two))
  t.assign_attributes(contents: { data: [['Sample', 'Val', ''], %w(Total 10 20)] }.to_json)
  check 'a cleared header never moves the header into the data', !t.save, t.errors.full_messages

  t = make.call([%w(X A B), ['1', '', '']], formulas.call('A' => '[X] + 1', 'B' => '[X] + 2'))
  save.call(t, [%w(X B), %w(1 3)])
  check 'a removed formula column leaves no formula behind', t.metadata.dig('obtFormulas', 'columns').keys == ['B'], t.metadata
  t = make.call([%w(X A B), ['1', '', ''], ['', '', '']], formulas.call('A' => '[X] + 1', 'B' => '[X] + 2'))
  save.call(t, [%w(X B), %w(1 3)])
  check 'a formula column removed together with a row leaves nothing', t.metadata.dig('obtFormulas', 'columns').keys == ['B'], t.metadata
  raise ActiveRecord::Rollback
end

puts "#{$failures} failures"
exit($failures.zero? ? 0 : 1)
