# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Fixtures for test/protocols_io_preview_check.js: the real modal body (Deface applied), one stubbed search card, and a show answer
# whose html is OpenbenchTaskLayout::ProtocolsIo.render_preview of the synthetic v4 fixture (spec/fixtures) with a hostile step
# added, plus a 1x1 PNG (the preview must not request it any more: it shows no images).
# Run (dev): .trial/bin/app.sh env OBT_PIO_FIXTURES=<dir> bin/rails runner addons/openbench_task_layout/test/protocols_io_preview_fixtures.rb
# (the dir must be inside the source tree, which is what the container sees; set FIXTURES in the .js to the same dir on the host).
team = User.find_by(email: 'admin@example.org').current_team
out = Pathname(ENV.fetch('OBT_PIO_FIXTURES', Rails.root.join('tmp/obt_pio').to_s))
FileUtils.mkdir_p(out)
modal = ProtocolsController.render(partial: 'protocols/index/protocolsio_modal_body', assigns: { current_team: team }, formats: [:html])
File.write(out.join('modal.json'), { html: modal }.to_json)
card = <<~HTML
  <div class='protocol-card' data-id='9876' data-protocol-source='protocolsio/v3'
    data-url='/teams/#{team.id}/build_external_protocol' data-show-url='/teams/#{team.id}/show_external_protocol'
    data-show-protocol-id='9876'><p class='protocol-title'>OBT synthetic plasmid check</p>
    <div class='card-footer'><div class='info-line'>1 step</div></div></div>
HTML
File.write(out.join('list.json'), { html: card, page_id: 0 }.to_json)
payload = JSON.parse(OpenbenchTaskLayout::Engine.root.join('spec/fixtures/protocols_io_v4_protocol.json').read)['payload']
hostile = <<~HTML
  <style>p{color:red}</style><script src="/obt-probe.js"></script><p onclick="window.parent.obtPwned=1">Hostile step text</p>
  <img id="ok-img" src="https://files.protocols.io/obt-check.png" onerror="window.parent.obtPwned=2">
  <img src="/obt-relative.png"><img src="https://evil.example/b.png" srcset="/obt-srcset.png 2x">
  <a href="/obt-link" target="_top">Linked label</a><form action="/obt-form"><input name="q" value="x"><button>go</button></form>
  <p style="background:url(/obt-style.png)">styled</p><svg><a xlink:href="/obt-svg">svgtext</a></svg>
  <video src="/obt-video.mp4" poster="/obt-poster.png"></video><input type="image" src="/obt-input.png">
HTML
payload['steps'] << { 'id' => 900004, 'guid' => 'F0000000000000000000000000000006', 'previous_guid' => 'C0000000000000000000000000000003',
                      'number' => '3', 'step' => hostile }
html = OpenbenchTaskLayout::ProtocolsIo.render_preview(payload, OpenbenchTaskLayout::ProtocolsIo.ordered_steps(payload))
File.write(out.join('show.json'), { protocol_source: 'protocolsio/v3', protocol_id: '9876',
  base_uri: 'https://www.protocols.io', html: html }.to_json)
puts "team #{team.id}; modal sandbox: #{modal[/<iframe[^>]*>/]}"
puts "preview html: #{JSON.parse(File.read(out.join('show.json')))['html']}"
File.binwrite(out.join('one.png'), 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=='.unpack1('m0'))
