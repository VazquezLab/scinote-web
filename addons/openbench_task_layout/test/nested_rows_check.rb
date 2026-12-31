# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Nested rows (nested_rows.rb; plan .trial/plans/nested-rows/plan-v2.md): Cell_Lines get computed Vials / Passages columns (sortable on
# the server, totals = direct lots + lot descendants, pooled lots listed but not counted, archived and unreadable lots left out, only
# vials counted), the lots of a line for its expanded rows (/obt/vials?nested=1), and Cell_Lots get a Parent line column. Everything
# through the running app's real requests. Run through .trial/bin/guards.sh: disposable copies only, synthetic records.
load File.expand_path('inventory_helpers.rb', __dir__)
V = OpenbenchTaskLayout::Vials
NR = OpenbenchTaskLayout::NestedRows

Repository.where('LOWER(TRIM(name)) IN (?)', V.lines + V.lots).each { |r| r.update_columns(name: "old #{r.id}") }
def named(name) = inventory.tap { |inv| inv.repo.update!(name: name) }
LINES = Repository.create!(name: 'Cell_Lines', team: TEAM, created_by: U).tap do |r|
  r.team_assignments.find_or_create_by!(team: TEAM) { |a| a.user_role = UserRole.find_predefined_normal_user_role; a.assigned_by = U; a.assigned = :manually }
end
LOTS = named('Cell_Lots')
def column(repo, name, type, **meta) = RepositoryColumn.create!(repository: repo, name: name, data_type: type, created_by: U, metadata: meta)
PASSAGE = column(LOTS.repo, 'Passage', 'RepositoryTextValue')
OWNER = column(LOTS.repo, 'Owner', 'RepositoryListValue')
STATUS = column(LOTS.repo, 'Status', 'RepositoryListValue')
MYCO = column(LOTS.repo, 'Myco', 'RepositoryListValue')
FROZEN = column(LOTS.repo, 'Freeze_Date', 'RepositoryDateValue')
def cell(row, col, value)
  return unless value

  val = col.data_type == 'RepositoryListValue' ? RepositoryListItem.find_or_create_by!(repository_column: col, data: value) { |i| i.created_by = i.last_modified_by = U }.id : value
  val = value.iso8601 if col.data_type == 'RepositoryDateValue'
  RepositoryCell.create_with_value!(row, col, val, U)
end
def line(name = uniq('Line')) = RepositoryRow.create!(repository: LINES, name: name, created_by: U, last_modified_by: U)
def parent(child, *parents) = parents.each { |p| RepositoryRowConnection.create!(parent: p, child: child, created_by: U, last_modified_by: U) }
def lot(vials, *parents, passage: nil, status: nil, myco: nil, frozen: nil, **rest)
  item(LOTS, vials, **rest).tap do |row|
    cell(row, PASSAGE, passage); cell(row, STATUS, status); cell(row, MYCO, myco); cell(row, FROZEN, frozen); parent(row, *parents)
  end
end
def rows(repo, client = WEB, **params)
  res = client.call(:post, "/repositories/#{repo.id}/repository_index_ag", { page: 1, per_page: 100, view_mode: 'active' }.merge(params))
  body = json(res)
  [res.code, (body['data'] || []).to_h { |r| [r.dig('attributes', 'name'), r['attributes']] }, body]
end
def totals(name, client = WEB) = rows(LINES, client)[1][name]&.dig('obt_vials')
def nested(row, client = WEB) = json(client.call(:get, "/obt/vials?id=#{row.id}&nested=1"))

A = line('QA nested A'); B = line('QA nested B'); C = line('QA nested C'); D = line('QA nested D (no lots)')
F1 = lot(9, A, passage: 'P2', myco: 'Negative', frozen: Date.new(2026, 3, 4), name: 'QA nested F1')
F2 = lot(3, A, passage: 'P7', name: 'QA nested F2')
F3 = lot(0, A, passage: 'P4', status: 'Closed', name: 'QA nested F3 used up')
AL = lot(2, F1, passage: 'P2', name: 'QA nested F1 aliquot')   # lot -> lot (aliquot): counted under A, once
POOL = lot(5, A, B, passage: 'P3', name: 'QA nested pool')    # several lines: listed, never counted
POOL_AL = lot(1, POOL, name: 'QA nested pool aliquot')         # its aliquot is pooled too
ML = lot(4, B, passage: 'P9', unit: LOTS.ml, name: 'QA nested mL lot')   # not in vials: not counted
C1 = lot(1, C, passage: 'p05', name: 'QA nested C1'); C2 = lot(1, C, passage: '1.5', name: 'QA nested C2')
C3 = lot(6, C, passage: 'thawed twice', name: 'QA nested C3')

section '1. Totals: direct lots + their aliquots, pooled lots listed but not counted, only vials' do
  code, all, body = rows(LINES)
  check 'the inventory table answers', code == '200', body.to_s[0, 200]
  a = all['QA nested A']['obt_vials']
  check 'A: 9 + 3 + 0 + aliquot 2 = 14 vials (the pooled lot and its aliquot are not counted)', a['vials'].to_s == '14' && a['pooled'] == 2, a
  b = all['QA nested B']['obt_vials']
  check 'B: the pooled lots are not counted, the mL lot is listed as not in vials', b['vials'].to_s == '0' && b['pooled'] == 2 && b['uncounted'] == 1, b
  check 'a line without lots: 0 vials, no passages', all['QA nested D (no lots)']['obt_vials']['vials'].to_s == '0' && all['QA nested D (no lots)']['obt_passages'].nil?
  check 'passage range of A: P2-P7', all['QA nested A']['obt_passages'] == 'P2-P7', all['QA nested A']['obt_passages']
  check 'passage forms: p05, 1.5 and text -> P1.5-P5', all['QA nested C']['obt_passages'] == 'P1.5-P5', all['QA nested C']['obt_passages']
  check 'the inventory JSON names the kind (line)', json(WEB.call(:get, "/repositories/#{LINES.id}")).dig('data', 'attributes', 'obt_nested_kind') == 'line'
end

section '2. Totals follow the stock: a placement raises it, a stock change, an archive' do
  box = StorageLocation.create!(name: uniq('Box'), team: TEAM, created_by: U, container: true, metadata: { display_type: 'grid', dimensions: [10, 10] })
  res = WEB.call(:post, "/storage_locations/#{box.id}/storage_location_repository_rows",
                 { storage_location_id: box.id, repository_row_id: F2.id, positions: (1..5).map { |n| [1, n] } })
  check 'placing 5 vials of a 3-vial lot', res.code.start_with?('2'), res.body.to_s[0, 200]
  wait_for(20) { totals('QA nested A')&.dig('vials').to_s == '16' }
  check 'stock follows the slots: A goes to 16', totals('QA nested A')['vials'].to_s == '16', totals('QA nested A')
  url = stock_url(LOTS, F1)
  web_stock(url, LOTS, 4) if url
  wait_for(20) { totals('QA nested A')&.dig('vials').to_s == '11' }
  check 'a stock change on F1 (9 -> 4): A goes to 11', totals('QA nested A')['vials'].to_s == '11', totals('QA nested A')
  F3.update!(archived: true, archived_by: U, archived_on: Time.current)
  AL.update!(archived: true, archived_by: U, archived_on: Time.current)
  check 'an archived lot is left out (aliquot archived: 11 -> 9)', totals('QA nested A')['vials'].to_s == '9', totals('QA nested A')
  AL.update!(archived: false, restored_by: U, restored_on: Time.current)
end

section '3. Sorting on the server, and page 2' do
  _, _, desc = rows(LINES, order: { column: 'obt_vials', dir: 'desc' })
  names = desc['data'].map { |r| r.dig('attributes', 'name') }
  check 'Vials, highest first: A (11) before C (2) before B and D (0)', names.index('QA nested A') < names.index('QA nested C') &&
        names.index('QA nested C') < names.index('QA nested B'), names
  _, _, asc = rows(LINES, order: { column: 'obt_passages', dir: 'asc' })
  pnames = asc['data'].map { |r| r.dig('attributes', 'name') }
  check 'Passages, lowest first: C (P1.5) before A (P2) before B (P3)', pnames.index('QA nested C') < pnames.index('QA nested A') &&
        pnames.index('QA nested A') < pnames.index('QA nested B'), pnames
  _, _, p1 = rows(LINES, per_page: 2, order: { column: 'obt_vials', dir: 'desc' })
  _, _, p2 = rows(LINES, per_page: 2, page: 2, order: { column: 'obt_vials', dir: 'desc' })
  first = p1['data'].map { |r| r.dig('attributes', 'name') }; second = p2['data'].map { |r| r.dig('attributes', 'name') }
  check 'page 2 continues page 1 (no line twice, the right lines)', first == names.first(2) && second == names[2, 2] && (first & second).empty?, [first, second]
  check 'the filtered count is unchanged by the computed columns', p1.dig('meta', 'filtered_count') == names.size, p1['meta']
  check 'the archived view still answers', rows(LINES, view_mode: 'archived')[0] == '200'
end

section '4. The lots of a line for its expanded rows' do
  got = nested(A)
  lots = got['lots'] || []
  check 'A lists its lots (direct, aliquot, pooled; archived F3 left out), in passage order',
        lots.map { |l| l['name'] } == ['QA nested F1', 'QA nested F1 aliquot', 'QA nested pool', 'QA nested F2', 'QA nested pool aliquot'], lots.map { |l| l['name'] }
  f1 = lots.find { |l| l['name'] == 'QA nested F1' }
  check 'a lot carries passage, freeze date, Myco, vials and its link', f1 && f1['passage'] == 'P2' && f1['freeze_date'] == '2026-03-04' &&
        f1['myco'] == 'Negative' && f1['vials'].to_s == '4' && f1['url'].to_s.include?("/repository_rows/#{F1.id}"), f1
  check 'the pooled lots are flagged pooled', lots.select { |l| l['pooled'] }.map { |l| l['name'] }.sort == ['QA nested pool', 'QA nested pool aliquot'], lots
  check 'B lists the pooled lots too', nested(B)['lots'].map { |l| l['name'] }.include?('QA nested pool')
  check 'a lot is not a line: nothing', WEB.call(:get, "/obt/vials?id=#{F1.id}&nested=1").body.strip == 'null'
  check 'the plain hover summary is unchanged (no nested list)', !json(WEB.call(:get, "/obt/vials?id=#{A.id}")).key?('lots')
end

section '5. Cell_Lots: Parent line column, sortable' do
  code, all, body = rows(LOTS.repo)
  check 'the lot table answers', code == '200', body.to_s[0, 200]
  check 'a lot shows its line, as a link', all['QA nested F1']['obt_parent_line']['names'] == 'QA nested A' &&
        all['QA nested F1']['obt_parent_line']['url'].to_s.include?("row_id=#{A.id}"), all['QA nested F1']['obt_parent_line']
  check 'an aliquot shows the line of its source lot', all['QA nested F1 aliquot']['obt_parent_line']['names'] == 'QA nested A'
  check 'a pooled lot shows both lines, without a link', all['QA nested pool']['obt_parent_line']['names'] == 'QA nested A; QA nested B' &&
        all['QA nested pool']['obt_parent_line']['url'].nil?, all['QA nested pool']['obt_parent_line']
  _, _, sorted = rows(LOTS.repo, order: { column: 'obt_parent_line', dir: 'asc' })
  parents = sorted['data'].map { |r| r.dig('attributes', 'obt_parent_line', 'names') }.compact
  check 'sorted by Parent line (A before B before C)', parents == parents.sort_by(&:downcase), parents
  check 'a line inventory never gets the lot column and vice versa', !all['QA nested F1'].key?('obt_vials') && !rows(LINES)[1]['QA nested A'].key?('obt_parent_line')
end

section '6. Only what the person can read' do
  viewer = member('QA nested reader')
  client = Client.new.sign_in(viewer.email, PASSWORD)
  check 'a member who can read both sees the same total', totals('QA nested A', client)&.dig('vials').to_s == totals('QA nested A')['vials'].to_s
  saved = LOTS.repo.team_assignments.to_a.map(&:attributes)
  LOTS.repo.team_assignments.destroy_all
  LOTS.repo.user_assignments.where(user: viewer).destroy_all
  t = totals('QA nested A', client)
  check 'without access to Cell_Lots: no vials counted and no lots listed (negative control of the scope)',
        t && t['vials'].to_s == '0' && t['pooled'].to_i.zero? && (nested(A, client)['lots'] || []).empty?, [t, nested(A, client)]
  check 'the owner still sees them', totals('QA nested A')['vials'].to_s != '0'
  saved.each { |attrs| TeamAssignment.create!(attrs.except('id', 'created_at', 'updated_at')) }
end

section '7. Snapshots and other inventories are untouched' do
  check 'a snapshot is never a line or lot inventory', NR.kind(RepositorySnapshot.new(name: 'Cell_Lines')).nil?
  other = inventory
  _, all, = rows(other.repo)
  check 'an ordinary inventory gets no computed columns', all.values.none? { |r| r.key?('obt_vials') || r.key?('obt_parent_line') }
end

section '8. Negative control: totals that also counted pooled lots would fail section 1' do
  normal = ActiveRecord::Base.connection.select_all(NR.line_totals_sql(LINES, U)).to_a.find { |r| r['line_id'] == A.id }
  NR.singleton_class.class_eval do
    alias_method :obt_real_totals, :line_totals_sql
    define_method(:line_totals_sql) { |repo, user| obt_real_totals(repo, user).sub(' FILTER (WHERE sh.lines = 1), 0) AS vials', ', 0) AS vials') }
  end
  wrong = ActiveRecord::Base.connection.select_all(NR.line_totals_sql(LINES, U)).to_a.find { |r| r['line_id'] == A.id }
  NR.singleton_class.class_eval { alias_method :line_totals_sql, :obt_real_totals; remove_method :obt_real_totals }
  check 'counting pooled lots gives a different (wrong) total, so section 1 really tests the rule', wrong['vials'] != normal['vials'], [normal, wrong]
end

finish!
