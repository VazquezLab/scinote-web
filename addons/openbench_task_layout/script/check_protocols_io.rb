# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Live check of the protocols.io import (shipped; never run at boot or by first-run.sh: it calls protocols.io).
# Run: deploy/bin/scinote-run.sh exec bin/rails runner addons/openbench_task_layout/script/check_protocols_io.rb
#      (dev: .trial/bin/app.sh bin/rails runner addons/openbench_task_layout/script/check_protocols_io.rb)
# Read-only, 4 requests: latest publications, search "PCR", the first hit's protocol (built, never saved), its public page (the
# add-on's token-free preview). Needs one user and one team in the database (any). Never prints the token or response bodies.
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

id = uri = user = team = nil
step_texts = []
obt_step('search "PCR"') do
  id = first[:id].to_s
  obt_fail('search "PCR"', 'first hit has no title') if first[:title].to_s.squish.empty?
  uri = first[:uri].to_s
  obt_fail('search "PCR"', 'first hit has no id or uri') unless id.match?(/\A\d+\z/) && uri.match?(OpenbenchTaskLayout::ProtocolsIo::URI_FORMAT)
end
obt_step('setup') do
  user = User.order(:id).first
  team = Team.order(:id).first
  obt_fail('setup', 'no user or team in this database') unless user && team
end
obt_step("protocol #{id}") do
  build = ProtocolImporters::BuildProtocolFromClientService.call(protocol_client_id: id, protocol_source: source,
                                                                  user_id: user.id, team_id: team.id, build_with_assets: false)
  obt_fail("protocol #{id}", build.errors.keys.join(',')) unless build.succeed?
  protocol = build.built_protocol
  obt_fail("protocol #{id}", 'no name or no steps') if protocol.name.blank? || protocol.steps.empty?
  obt_fail("protocol #{id}", 'saved (must be build only)') if protocol.persisted?
  # first words of each step's text, to find the steps in the public page below
  step_texts = protocol.steps.map { |st| Nokogiri::HTML5.fragment(st.description.to_s).text.downcase.scan(/[[:alnum:]]+/).first(4) }
                       .select { |words| words.size >= 2 }
  files = build.steps_assets.values.flatten.compact.size
  puts "ok   protocol #{id}: #{protocol.steps.size} step(s), #{files} step file(s) (not imported)"
end
obt_step("preview #{uri}") do
  preview = OpenbenchTaskLayout::ProtocolsIo.fetch_preview(uri)
  # the page must be the protocol's own page: its text contains the start of the title the search returned
  text = Nokogiri::HTML5.fragment(preview.body).text.squish.downcase
  obt_fail("preview #{uri}", 'page does not show the protocol title') unless text.include?(first[:title].to_s.squish.downcase[0, 30])
  # ... and the protocol's steps: the first (up to four) words of at least one step from the API detail appear in the page
  # (steps whose opening words also occur in the title are not evidence: the title alone would match them)
  title_words = " #{first[:title].to_s.downcase.scan(/[[:alnum:]]+/).join(' ')} "
  evidence = step_texts.map { |w| " #{w.join(' ')} " }.reject { |w| title_words.include?(w) }
  obt_fail("preview #{uri}", 'the protocol has no step text to compare') if evidence.empty?
  words = " #{text.scan(/[[:alnum:]]+/).join(' ')} "
  obt_fail("preview #{uri}", 'page has no protocol content') unless evidence.any? { |w| words.include?(w) }
  puts "ok   preview #{uri}: #{preview.body.bytesize} bytes after cleaning"
end
puts "record: id #{id}, uri #{uri}"
puts 'PROTOCOLS_IO_OK'
