# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Live check of the protocols.io import (shipped; never run at boot or by first-run.sh: it calls protocols.io).
# Run: deploy/bin/scinote-run.sh exec bin/rails runner addons/openbench_task_layout/script/check_protocols_io.rb
#      (dev: .trial/bin/app.sh bin/rails runner addons/openbench_task_layout/script/check_protocols_io.rb)
# Read-only, 4 API requests (all with the token, all to www.protocols.io/api): latest publications (v3), search "PCR" (v3),
# the first hit's protocol via v4 (content_format=json; built, never saved; images are not downloaded: that happens only on
# import), and the same protocol again for the add-on's preview (rendered from the v4 data, as the controller does). Needs one user and one team in the database (any). Never prints the token or bodies.
# Last line: PROTOCOLS_IO_OK (exit 0) | PROTOCOLS_IO_FAILED <step>: <error> (exit 1) | PROTOCOLS_IO_DISABLED (exit 3, no token).
ActiveRecord::Base.logger = nil

def obt_step(label)
  yield
rescue SystemExit
  raise
rescue StandardError => e
  obt_fail(label, e.class.name)
end

def obt_fail(step, error)
  puts "PROTOCOLS_IO_FAILED #{step}: #{error}"
  exit 1
end

unless Protocol.protocols_io_enabled?
  puts 'PROTOCOLS_IO_DISABLED (PROTOCOLS_IO_ACCESS_TOKEN is not set)'
  exit 3
end
obt_step('hooks') do
  obt_fail('hooks', 'add-on hooks not installed') unless OpenbenchTaskLayout::ProtocolsIo.installed?
  puts 'ok   add-on hooks installed'
end

source = OpenbenchTaskLayout::ProtocolsIo::SOURCE
first = nil
[['latest publications', {}], ['search "PCR"', { key: 'PCR' }]].each do |label, query|
  obt_step(label) do
    call = ProtocolImporters::SearchProtocolsService.call(protocol_source: source, query_params: query)
    obt_fail(label, call.errors.to_h.keys.join(',')) unless call.succeed?
    list = call.protocols_list[:protocols]
    obt_fail(label, 'no protocols returned') if list.blank?
    first = list.first if query[:key]
    puts "ok   #{label}: #{list.size} protocol(s)"
  end
end

id = user = team = nil
obt_step('search "PCR"') do
  id = first[:id].to_s
  obt_fail('search "PCR"', 'first hit has no title') if first[:title].to_s.squish.empty?
  obt_fail('search "PCR"', 'first hit has no valid id') unless OpenbenchTaskLayout::ProtocolsIo.valid_id?(id)
end
obt_step('setup') do
  user = User.order(:id).first
  team = Team.order(:id).first
  obt_fail('setup', 'no user or team in this database') unless user && team
end
# the words of HTML text, with every text node kept apart (list items and cells do not run together)
def obt_words(node_or_html)
  node = node_or_html.is_a?(String) ? Nokogiri::HTML5.fragment(node_or_html) : node_or_html
  node.xpath('.//text()').map(&:text).join(' ').downcase.scan(/[[:alnum:]]+/)
end

built = []
built_tables = []
built_name = nil
obt_step("protocol #{id}") do
  build = ProtocolImporters::BuildProtocolFromClientService.call(protocol_client_id: id, protocol_source: source,
                                                                  user_id: user.id, team_id: team.id, build_with_assets: false)
  obt_fail("protocol #{id}", build.errors.keys.join(',')) unless build.succeed?
  protocol = build.built_protocol
  obt_fail("protocol #{id}", 'no name or no steps') if protocol.name.blank? || protocol.steps.empty?
  obt_fail("protocol #{id}", 'saved (must be build only)') if protocol.persisted?
  ordered = protocol.steps.sort_by(&:position)
  built = ordered.map(&:description)
  built_tables = ordered.map { |st| st.tables.map(&:contents) }
  built_name = protocol.name
  # the build itself must carry instructions: at least one built step with two or more words of text
  if ordered.none? { |st| obt_words(st.description.to_s).size >= 2 }
    obt_fail("protocol #{id}", 'no step text')
  end
  # ... and no step may be empty (text, an image or a table each count)
  if ordered.any? { |st| obt_words(st.description.to_s).empty? && st.tables.empty? && !st.description.to_s.match?(/<img\b/i) }
    obt_fail("protocol #{id}", 'a step is empty')
  end
  files = build.steps_assets.values.flatten.compact.size
  puts "ok   protocol #{id}: #{protocol.steps.size} step(s), #{files} step file(s) (not imported)"
end
obt_step("preview #{id}") do
  payload, steps, normalized_all = OpenbenchTaskLayout::ProtocolsIo.fetch_protocol(id)
  # protocols.io's own count (stats.number_of_steps), when given, must match the chain (a truncated answer would not); only
  # checked here, not on import, until a real record confirms the count's rules (substeps, sections)
  reported = payload.dig('stats', 'number_of_steps')
  obt_fail("preview #{id}", "#{steps.size} step(s), protocols.io reports #{reported}") if reported.is_a?(Integer) && reported != steps.size
  # the preview's answer must describe the same protocol as the build: same name, the same step descriptions and step tables,
  # built the same way
  normalized = normalized_all[:protocol]
  again_tables = normalized[:steps].map do |st|
    ProtocolImporters::TablesBuilder.extract_tables_from_html_string(st[:description][:body], true).map(&:contents)
  end
  again = normalized[:steps].map { |st| ProtocolImporters::StepDescriptionBuilder.generate(st.deep_dup.with_indifferent_access) }
  unless again == built && again_tables == built_tables && normalized[:name] == built_name
    obt_fail("preview #{id}", 'preview and build differ')
  end
  html = OpenbenchTaskLayout::ProtocolsIo.render_preview(payload, steps, normalized_all)
  # the preview shows the protocol the search returned: the template's own top-level <h1> starts with that title, and so
  # does the built name
  fragment = Nokogiri::HTML5.fragment(html)
  h1 = fragment.children.find { |n| n.name == 'h1' }&.text.to_s.squish.downcase
  want = first[:title].to_s.squish.downcase[0, 30]
  unless want.present? && h1.start_with?(want) && built_name.to_s.squish.downcase.start_with?(want)
    obt_fail("preview #{id}", 'preview does not show the protocol title')
  end
  # ... and the protocol's steps: the first (up to four) words of at least one step's rendered text appear in the steps part of
  # the preview: everything after the template's own top-level "Steps" heading (upstream HTML is re-serialized inside a <div>
  # each, so it cannot add a top-level heading; the description and other sections come before it)
  evidence = normalized[:steps].map { |st| obt_words(st[:description][:obt_html].to_s).first(4) }
                               .map { |w| w.size >= 2 ? " #{w.join(' ')} " : nil }
  obt_fail("preview #{id}", 'the protocol has no step text to compare') if evidence.compact.empty?
  heading = fragment.children.find { |n| n.name == 'h2' && n.text.squish == 'Steps' }
  obt_fail("preview #{id}", 'preview has no steps section') unless heading
  # step bodies only (each a top-level <div> after the heading; the step names are <h3> and do not count)
  # each step's own body, in order: one top-level <div> per step, holding that step's opening words
  bodies = heading.xpath('following-sibling::div')
  obt_fail("preview #{id}", 'preview has no step text') unless bodies.size == steps.size
  evidence.each_with_index do |w, i|
    next unless w # image- or table-only step: nothing to compare

    obt_fail("preview #{id}", "preview has no step text for step #{i + 1}") unless " #{obt_words(bodies[i]).join(' ')} ".include?(w)
  end
  loads = fragment.css('*').any? { |n| %w(img script link iframe).include?(n.name) || n.key?('src') || n.key?('href') }
  obt_fail("preview #{id}", 'preview would load a resource') if loads
  puts "ok   preview #{id}: #{html.bytesize} bytes after cleaning"
end
puts "record: id #{id}"
puts 'PROTOCOLS_IO_OK'
