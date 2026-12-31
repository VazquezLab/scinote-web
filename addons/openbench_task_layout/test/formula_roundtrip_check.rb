# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Formula tables through core's copy paths: save to repository, load from repository (both also keep the step link), and the .eln
# export/import round trip (exporter XML parsed the way the browser importer does it; .eln carries no step links, by design: the
# importer builds new steps). Plus the DOCX converter keeping Notes table headers. Adds a synthetic step to an existing task's
# protocol; everything is rolled back:
#   .trial/bin/app.sh bin/rails runner addons/openbench_task_layout/test/formula_roundtrip_check.rb
$failures = 0
def check(name, ok, detail = nil)
  return puts("ok   #{name}") if ok

  $failures += 1
  puts "FAIL #{name} #{detail.inspect[0, 600]}"
end

A = OpenbenchTaskLayout::StepAnchor
u = User.find_by!(email: 'admin@example.org')
rows = ->(t) { JSON.parse(t.reload.contents_utf_8)['data'] }
formula_table = ->(step) { step.tables.find { |t| t.metadata.dig('obtFormulas', 'columns').present? } }
expected = [['a', 'zero', 'twice', 'small', 'ne'], %w(3 0 6 0 1), ['0.5', '0', '1', '1', '1']]
columns = { 'zero' => '[a] * 0', 'twice' => '[a] * 2', 'small' => 'IF([a] <= 1, 1, 0)', 'ne' => 'IF([a] <> 2, 1, 0)' }

ActiveRecord::Base.transaction do
  task = MyModule.joins(:protocols).first!
  protocol = task.protocol
  step = protocol.steps.create!(name: 'obt roundtrip step', position: protocol.steps.count, user: u, completed: false)
  table = step.tables.create!(name: 'obt roundtrip', team: protocol.team, created_by: u, last_modified_by: u,
                              contents: { data: [['a', 'zero := [a] * 0', 'twice := [a] * 2', 'small := IF([a] <= 1, 1, 0)',
                                                  'ne := IF([a] <> 2, 1, 0)'], ['3', '', '', '', ''], ['0.5', '', '', '', '']] }.to_json)
  step.step_orderable_elements.create!(position: step.next_element_position, orderable: table.step_table)
  check 'computed on save, a result of 0 is stored', rows.call(table) == expected, rows.call(table)
  check 'formulas stored', table.metadata.dig('obtFormulas', 'columns') == columns, table.metadata
  check 'calculated 0 in cell meta', table.metadata['cells'].any? { |c| c['row'] == 1 && c['col'] == 1 && c['calculated'] == '0' }, table.metadata['cells']
  uid = A.uid_for(step)

  # save to repository (deep clone)
  repo = protocol.copy_to_repository(Protocol.new(name: "obt roundtrip #{SecureRandom.hex(3)}"), u)
  check 'saved to repository', repo.persisted?, repo.errors.full_messages
  rstep = repo.steps.find_by!(name: 'obt roundtrip step')
  rt = formula_table.call(rstep)
  check 'repository copy keeps formulas and values', rt && rt.metadata.dig('obtFormulas', 'columns') == columns && rows.call(rt) == expected,
        rt && [rt.metadata, rows.call(rt)]
  check 'repository copy keeps the step link', A.where(step_id: rstep.id).pick(:uid) == uid

  # publish it (as ProtocolsController#publish does), then load it back (replace mode) into the task protocol
  repo.update!(published_by: u, published_on: DateTime.now, protocol_type: :in_repository_published_original)
  protocol.load_from_repository(repo, u)
  lstep = protocol.reload.steps.find_by!(name: 'obt roundtrip step')
  check 'load replaced the step (a new record, the original is gone)', lstep.id != step.id && !Step.exists?(step.id), [lstep.id, step.id]
  lt = formula_table.call(lstep)
  check 'loaded protocol keeps formulas and values', lt && lt.metadata.dig('obtFormulas', 'columns') == columns && rows.call(lt) == expected,
        lt && [lt.metadata, rows.call(lt)]
  check 'loaded protocol keeps the step link', A.uid_for(lstep) == uid, [A.uid_for(lstep), uid]

  # .eln: the exporter's XML, read like import.js (children('metadata').text(), hex contents -> base64)
  exporter = Object.new.extend(ProtocolsExporterV2)
  xml = Nokogiri::XML(exporter.send(:generate_protocol_xml, repo))
  xml.remove_namespaces!
  node = xml.xpath('//step').find { |s| s.at_xpath('name')&.text == 'obt roundtrip step' }
  tnode = node&.at_xpath('.//elnTable')
  check 'exported XML has the table metadata', tnode && JSON.parse(tnode.at_xpath('metadata').text).dig('obtFormulas', 'columns') == columns,
        tnode&.at_xpath('metadata')&.text
  json = { 'name' => "obt roundtrip import #{SecureRandom.hex(3)}", 'steps' => { '0' => {
    'name' => 'obt roundtrip step', 'stepElements' => { '0' => { 'type' => 'StepTable', 'elnTable' => {
      'name' => tnode.at_xpath('name').text, 'metadata' => tnode.at_xpath('metadata').text,
      'contents' => Base64.strict_encode64([tnode.at_xpath('contents').text].pack('H*'))
    } } }
  } } }
  imported = ProtocolsImporterV2.new(u, protocol.team).import_new_protocol(json)
  it = formula_table.call(imported.steps.first)
  check '.eln import keeps formulas (incl. <= and <>) and values', it && it.metadata.dig('obtFormulas', 'columns') == columns &&
    rows.call(it) == expected, it && [it.metadata, rows.call(it)]

  check '.eln import: new step without a link id (not carried in .eln)', A.where(step_id: imported.steps.first.id).empty?

  raise ActiveRecord::Rollback
end

# DOCX: header cells (Tiptap writes <th>) reach the Word table, formula line included; the caller's document is not changed
html = Nokogiri::HTML('<table><tbody><tr><th><p>MW</p></th><th><p>Mass</p><p class="obt-formula">[MW] * 2</p></th></tr>' \
                      '<tr><td><p>3</p></td><td><p><span class="obt-calc">6</span></p></td></tr></tbody></table>')
docx_rows = Reports::HtmlToWordConverter.new(nil, {}).send(:tiny_mce_table_element, html.at('table'))[:data]
flat = ->(x) { x.is_a?(Hash) ? [x[:value], *Array(x[:children]).flat_map(&flat), *(x[:data].is_a?(Array) ? x[:data].flat_map(&flat) : [])] : Array(x).flat_map(&flat) }
check 'DOCX: header row kept with the formula line', docx_rows.size == 2 && flat.call(docx_rows.first).compact.join(' ').include?('[MW] * 2'),
      docx_rows.first
check 'DOCX: the source HTML still has its <th>', html.css('th').size == 2

puts "#{$failures} failures"
exit($failures.zero? ? 0 : 1)
