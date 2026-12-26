# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# protocols.io import on API v4 (lib/openbench_task_layout/protocols_io*.rb, app/overrides/protocols/protocols_io.rb), at the
# controller boundary, offline: WebMock blocks every real connection, so a dummy token never leaves the test process.
# Fixture: spec/protocols_io_draft_fixture.rb, SYNTHETIC (invented text, the structures of real v4 content_format=json answers).
# Real protocols (117877, 223457, 441, 92033) are NOT in the repository (third-party content); the group "real protocols.io
# fixtures" reads them from OBT_PIO_REAL_FIXTURES (a directory of <id>.json answers) and is skipped when it is absent.
# Run (test DB; MAIL_FROM only satisfies the user factory's confirmation mail):
#   .trial/bin/app.sh env RAILS_ENV=test PROTOCOLS_IO_ACCESS_TOKEN=obt-dummy-bearer MAIL_FROM=noreply@example.invalid \
#     bundle exec rspec addons/openbench_task_layout/spec/protocols_io_spec.rb
#   (real fixtures: prefix APPTAINER_BIND=<dir>:/obt-pio-fixtures:ro and add OBT_PIO_REAL_FIXTURES=/obt-pio-fixtures to env)
require 'rails_helper'
require_relative 'protocols_io_draft_fixture'

PIO_API = %r{\Ahttps://www\.protocols\.io/api/v3/}
PIO_SENTINEL = 'obt-sentinel-7f3c'
PIO = OpenbenchTaskLayout::ProtocolsIo

RSpec.shared_context 'obt protocols.io' do
  around do |example|
    WebMock.disable_net_connect!
    saved = ENV.fetch('PROTOCOLS_IO_ACCESS_TOKEN', nil)
    raise 'run with PROTOCOLS_IO_ACCESS_TOKEN=obt-dummy-bearer' if saved.blank?

    example.run
  ensure
    ENV['PROTOCOLS_IO_ACCESS_TOKEN'] = saved
  end

  let(:json_headers) { { 'Content-Type' => 'application/json' } }
  let(:v4_fixture) { ObtPioFixture.answer }

  def without_token
    ENV.delete('PROTOCOLS_IO_ACCESS_TOKEN')
  end

  def v4_url(id)
    "https://www.protocols.io/api/v4/protocols/#{id}?content_format=json"
  end

  # a Draft.js JSON string of plain paragraphs
  def draft(*texts)
    ObtPioFixture.paragraphs(*texts)
  end

  # the v4 answer for <id>; the block may change the parsed fixture
  def stub_v4(id)
    data = ObtPioFixture.answer(id.to_i)
    yield data if block_given?
    stub_request(:get, v4_url(id)).to_return(status: 200, body: data.to_json, headers: json_headers)
  end

  def requests_made
    WebMock::RequestRegistry.instance.requested_signatures.hash.values.sum
  end

  # everything written to Rails' log and to the API client's log while the block runs
  def captured_logs
    io = StringIO.new
    client = ProtocolImporters::ProtocolsIo::V3::ApiClient
    saved_rails = Rails.logger
    saved_client = client.default_options[:logger]
    Rails.logger = ActiveSupport::Logger.new(io)
    client.default_options[:logger] = Logger.new(io)
    yield
    io.string
  ensure
    Rails.logger = saved_rails
    client.default_options[:logger] = saved_client
  end
end

RSpec.shared_context 'obt protocols.io images' do
  let(:png) { Vips::Image.black(6, 4).pngsave_buffer }
  let(:jpeg) { Vips::Image.black(8, 8).jpegsave_buffer }

  before do
    stub_const('OpenbenchTaskLayout::ProtocolsIo::Images::PAUSE', 0)
    allow(PIO::Images).to receive(:resolve).and_return('93.184.216.34') # a public address; no DNS in specs
  end

  def stub_image(url, body, status: 200, headers: { 'Content-Type' => 'image/png' })
    stub_request(:get, url).to_return(status: status, body: body, headers: headers)
  end

  def stub_fixture_images
    { gel: stub_image('https://files.protocols.io/files/obt-gel.png', png),
      result: stub_image('https://content.protocols.io/files/obt-result.jpg', jpeg, headers: { 'Content-Type' => 'image/jpeg' }) }
  end
end

describe ExternalProtocolsController, type: :controller do
  include_context 'obt protocols.io'
  include_context 'obt protocols.io images'
  login_user
  render_views

  let(:user) { subject.current_user }
  let(:team) { create :team, created_by: user }
  let(:other_team) { create :team, created_by: create(:user) }

  before { create(:viewer_role) unless UserRole.find_predefined_viewer_role }

  def build(id, team_id: team.id)
    get :new, params: { team_id: team_id, protocol_source: 'protocolsio/v3', protocol_client_id: id }
  end

  def form_value(html, name)
    Nokogiri::HTML(html).at_css("[name=\"#{name}\"]")&.[]('value')
  end

  # GET new for the synthetic fixture -> the params the form would post
  def converted(id = 424_242, &block)
    stub_v4(id, &block)
    build(id.to_s)
    expect(response).to have_http_status(:success)
    html = JSON.parse(response.body)['html']
    WebMock.reset_executed_requests!
    { team_id: team.id, source: 'protocolsio/v3', obt_pio_images: form_value(html, 'obt_pio_images'),
      protocol: %w(name authors published_on protocol_type description steps).index_with { |f| form_value(html, "protocol[#{f}]") } }
  end

  def import(params)
    post :create, params: params, format: :json
    response.successful? ? Protocol.find(JSON.parse(response.body).dig('protocol', 'id')) : nil
  end

  def step_texts(protocol)
    protocol.steps.order(:position).map { |s| s.step_texts.first.text }
  end

  # the HTML core shows for a saved step text (StepTextSerializer#text_view: tinymce_render, then custom_auto_link)
  def displayed(step_text)
    StepTextSerializer.new(step_text, scope: { user: user }).text_view
  end

  it 'has the add-on hooks installed, once, also after another install' do
    PIO.install!
    expect(PIO.installed?).to be true
    client = ProtocolImporters::ProtocolsIo::V3::ApiClient
    PIO.install!
    # core's originals stay core's (never captured from an earlier override)
    %i(single_protocol check_for_response_errors).each do |name|
      expect(PIO.core(client, name).source_location.first).to include('/app/utilities/protocol_importers/')
    end
    expect(described_class.ancestors.count(PIO::ControllerHook)).to eq 1
    expect(TinyMceAsset.singleton_class.ancestors.count(PIO::Images::Bind)).to eq 1
    expect(ProtocolImporters::StepDescriptionBuilder.singleton_class.ancestors.count(PIO::RenderedHtml)).to eq 1
  end

  it "disables core's public-page fetch (no request)" do
    expect { ProtocolImporters::ProtocolsIo::V3::ApiClient.new.protocol_html_preview('x') }
      .to raise_error(ProtocolImporters::ProtocolsIo::V3::Error)
    expect(requests_made).to eq 0
  end

  describe 'POST create (the posted form is untrusted)' do
    let(:steps) do
      [{ name: 'Synthetic step A', position: 7, description: '<p>Mix synthetic reagent Q.</p>',
         attachments: [{ name: 'a.pdf', url: 'https://files.protocols.io/a.pdf' },
                       { name: 'x', url: 'http://127.0.0.1:3100/x' }],
         tables_attributes: [{ contents: { data: [%w(a b), %w(1 2)] }.to_json }] },
       { name: 'Synthetic step B', position: 3, description: '<p>Spin.</p>',
         attachments: [{ name: 'y', url: 'http://169.254.169.254/latest/meta-data/' }] }].to_json
    end
    let(:params) do
      { team_id: team.id, source: 'other',
        protocol: { name: 'OBT synthetic import', authors: 'A. Fictional', published_on: Time.now.to_i,
                    protocol_type: 'in_repository_draft', description: '<p>Synthetic.</p>', steps: steps } }
    end

    it 'imports text and steps in posted order, drops posted tables and files, and records the protocols.io activity' do
      protocol = nil
      expect { protocol = import(params) }.to change(Protocol, :count).by(1)
      expect(response).to have_http_status(:success)
      expect(protocol.steps.order(:position).map { |s| [s.name, s.position] }).to eq [['Synthetic step A', 0], ['Synthetic step B', 1]]
      expect(protocol.steps.sum { |s| s.tables.count }).to eq 0
      expect(protocol.steps.sum { |s| s.assets.count }).to eq 0
      expect(Activity.where(type_of: :import_protocol_in_repository_from_protocols_io, subject: protocol)).to exist
      expect(requests_made).to eq 0
    end

    it 'puts the template name into the success message as text (core shows the message as HTML)' do
      params[:protocol][:name] = 'Growth <img src="https://evil.example/x"> & <37 C'
      protocol = import(params)
      expect(protocol.name).to include('<img')
      message = Nokogiri::HTML5.fragment(JSON.parse(response.body)['message'])
      expect(message.css('img')).to be_empty
      expect(message.at_css('strong').text).to eq protocol.name
    end

    it 'grants the requested team-wide role on the imported template' do
      user.update!(current_team_id: team.id)
      role = UserRole.find_predefined_viewer_role
      protocol = import(params.deep_merge(protocol: { default_public_user_role_id: role.id }))
      expect(protocol.team_assignments.where(team: team, user_role: role)).to exist
    end

    it 'stores only the import policy: no scripts, handlers, foreign images, bad links, free CSS or forged tokens' do
      # unclaimed uploads (saved false; created saved, as test jobs run inline and would delete them at once)
      victim = TinyMceAsset.create!(team: other_team).tap { |a| a.update_column(:saved, false) }
      own_team_victim = TinyMceAsset.create!(team: team).tap { |a| a.update_column(:saved, false) }
      tokens = [victim, own_team_victim].map { |a| Base62.encode(a.id) }
      chip = OpenbenchTaskLayout::ProtocolsIo::Draft::CHIP
      hostile = '<p onclick="alert(1)">Text<script>alert(2)</script></p><img src="https://evil.example/x" alt="Evil">' \
                '<img src="https://content.protocols.io:444/files/x.png" alt="Port"><img src="x" onerror="alert(3)" alt="Err">' \
                '<p style="position:fixed; top:0">fixed</p><span style="display:none">hidden</span>' \
                "<span style=\"#{chip}\">chip kept</span>" \
                '<a href="//evil.example/x">proto</a><a href="javascript:alert(4)">js</a><a href="/files/ok.pdf">rel</a>' \
                '<a href="https://content.protocols.io/files/x.pdf?sig=1">signed</a> https://files.protocols.io/f/a.png?X-Amz-Signature=zz ' \
                '<a href="https://CONTENT.protocols.io./files/y.pdf#frag">upper</a><a href="https://content%2Eprotocols.io/z">pct</a>' \
                "<img data-mce-token=\"#{tokens[0]}\" src=\"\" alt=\"forged\"><p>data-mce-token=\"#{tokens[0]}\"</p>" \
                "<pre>data-mce-token=\"#{tokens[1]}\"</pre><div data-obt-pio-image=\"k\">box</div><iframe src=\"https://evil.example\"></iframe>" \
                "<img src=\"https://evil.example/y\" alt='data-mce-token=\"#{tokens[1]}\"'>" \
                '<p>split https://files.protocols.io/a.png?<strong>X-Amz-Sig</strong>=qq end</p>' \
                '<p><em>https://content.protocols.io/b.png?</em>X-Amz-Cred=ww</p>top https://files.protocols.io/c?<b>Sig</b>=ee'
      steps = [{ name: 'Hostile', position: 0, description: hostile }].to_json
      protocol = import(params.deep_merge(protocol: { steps: steps, description: hostile,
                                                      name: 'Name https://content.protocols.io/f?sig=n', authors: 'A https://files.protocols.io?x=1' }))
      expect(response).to have_http_status(:success)
      expect([protocol.name, protocol.authors].join).not_to include('sig=n', 'x=1')
      [step_texts(protocol).first, protocol.description, displayed(protocol.steps.first.step_texts.first)].each do |html|
        ['<script', 'onclick', 'onerror', 'evil.example', ':444', 'position:fixed', 'display', 'javascript:', 'sig=1', 'X-Amz',
         'zz ', '#frag', '%2E', '<iframe', 'data-obt-pio-image', '<img', 'X-Amz-Sig', 'qq', 'Cred', 'Sig</', '=ee'].each do |bad|
          expect(html).not_to include(bad), "#{bad.inspect} in #{html}"
        end
        expect(html).to include('chip kept', 'href="https://www.protocols.io/files/ok.pdf"', '[protocols.io file]', '[Evil]', 'Text')
        expect(html).to include(PIO.canonical_style(chip)).or include(chip)
      end
      expect(victim.reload.object).to be_nil
      expect(own_team_victim.reload.object).to be_nil
      expect(TinyMceAsset.where(object: protocol.steps.first.step_texts.first)).to be_empty
      # a later ordinary save (core's raw-text scan, no import staging) cannot claim them through the stored text either
      step_text = protocol.steps.first.step_texts.first
      expect(step_text.text).not_to include('data-mce-token="')
      TinyMceAsset.update_images(step_text, '[]', user)
      TinyMceAsset.update_images(protocol, '[]', user)
      expect(victim.reload.object).to be_nil
      expect(own_team_victim.reload.object).to be_nil
    end

    it 'refuses posted fields beyond the form limit, and a missing name' do
      stub_const('OpenbenchTaskLayout::ProtocolsIo::MAX_FORM_BYTES', 2_000)
      big = [{ name: 'x', description: "<p>#{'y' * 3_000}</p>" }].to_json
      expect { post :create, params: params.deep_merge(protocol: { steps: big }), format: :json }.not_to change(Protocol, :count)
      expect(response).to have_http_status(:bad_request)
      post :create, params: params.deep_merge(protocol: { name: nil }), format: :json
      expect(response).to have_http_status(:bad_request)
    end

    it 'refuses malformed posted steps with 400 and saves nothing' do
      bad = [5, '{}', '[1]', [{ name: 'x', description: 5 }].to_json, [{ name: 'x' * 256, description: '' }].to_json,
             [{ name: 'x', description: 'y' * (Constants::RICH_TEXT_MAX_LENGTH + 1) }].to_json,
             Array.new(PIO::MAX_STEPS + 1) { { name: 'x', description: '' } }.to_json, 'not json']
      bad.each do |value|
        expect { post :create, params: params.deep_merge(protocol: { steps: value }), format: :json }.not_to change(Protocol, :count)
        expect(response).to have_http_status(:bad_request), value.to_s[0, 40]
        expect(response.body).to include(PIO::INVALID_IMPORT)
      end
      expect { post :create, params: { team_id: team.id, protocol: 'x' }, format: :json }.not_to change(Protocol, :count)
      expect(response).to have_http_status(:bad_request)
    end

    it 'refuses a user without permission on the team (403, nothing saved, no request)' do
      expect { post :create, params: params.merge(team_id: other_team.id), format: :json }.not_to change(Protocol, :count)
      expect(response).to have_http_status(:forbidden)
      expect(requests_made).to eq 0
    end

    it 'is closed without the token' do
      without_token
      expect { post :create, params: params, format: :json }.not_to change(Protocol, :count)
      expect(response).to have_http_status(:forbidden)
    end

    it 'keeps the posted form within Rack 3.2.7 urlencoded limit by the conversion margin (3.5 of 4 MiB)' do
      parser = Rack::QueryParser.make_default(32)
      expect(parser.bytesize_limit).to eq 4 * 1024 * 1024
      expect(PIO::MAX_FORM_BYTES).to be < parser.bytesize_limit
    end
  end

  describe 'GET show (preview from v4 API data)' do
    def show(id, source: 'protocolsio/v3', team_id: team.id)
      get :show, params: { team_id: team_id, protocol_source: source, protocol_id: id }, format: :json
    end

    it 'renders the preview from one v4 request with the bearer; the HTML loads nothing' do
      api = stub_v4(424_242)
      show('424242')
      expect(response).to have_http_status(:success)
      json = JSON.parse(response.body)
      expect(json['base_uri']).to eq 'https://www.protocols.io'
      expect(json['protocol_id']).to eq '424242'
      html = json['html']
      expect(html).to include('OBT synthetic plasmid check', 'Ada Fictional, Bo Placeholder', 'Thaw the',
                              'Step 1: Preparation', 'Step 1.1: Preparation', 'Step 2', 'Centrifuge the synthetic lysate',
                              'Synthetic buffer QX — Fictional Supplies, cat. SQX-1', 'Wear gloves.', '[Gel image]',
                              '<li>First instruction', 'Buffer A', '25 µL', 'Note', 'Safety information', '1000 x g, 4 °C, 5 min')
      # steps in chain order, not in API array order
      expect(html.index('Thaw the')).to be < html.index('Centrifuge the synthetic')
      expect(html.index('Centrifuge the synthetic')).to be < html.index('Record the synthetic dilution')
      ['<img', '<a', '<script', '<style', 'Hidden reagent', '987654'].each { |bad| expect(html).not_to include(bad) }
      nodes = Nokogiri::HTML5.fragment(html).css('*')
      expect(nodes.map(&:name) & %w(img a script style iframe link)).to be_empty
      expect(nodes.flat_map { |n| n.attributes.keys }.uniq - %w(colspan rowspan alt title start value)).to be_empty
      expect(a_request(:get, v4_url(424_242)).with(headers: { 'Authorization' => 'Bearer obt-dummy-bearer' })).to have_been_made.once
      expect(api).to have_been_requested.once
      expect(requests_made).to eq 1
    end

    it 'answers private and nonexistent protocols with the same error' do
      stub_v4(11) { |d| d['payload']['public'] = false }
      stub_v4(12) { |d| d['payload'].delete('public') }
      stub_request(:get, v4_url(13)).to_return(status: 400, body: { status_code: 1, status_text: 'not found' }.to_json,
                                               headers: json_headers)
      bodies = %w(11 12 13).map do |id|
        show(id)
        expect(response).to have_http_status(:bad_request)
        response.body
      end
      expect(bodies.uniq.size).to eq 1
      expect(bodies.first).not_to include('not found')
    end

    it 'refuses malformed predecessor, cases and rich-text fields, and what the import refuses (no usable date)' do
      stub_v4(27) { |d| d['payload']['steps'][1]['previous_guid'] = false } # the root (step A, listed second)
      stub_v4(271) { |d| d['payload']['steps'][1].delete('previous_guid') } # the root's predecessor omitted
      stub_v4(272) { |d| d['payload']['steps'][1]['step'] = { 'text' => 'Thaw the buffer on ice' } } # not a string
      stub_v4(273) { |d| d['payload']['steps'][1]['step'] = '{"blocks": [' } # broken JSON
      stub_v4(275) { |d| d['payload']['steps'][1]['step'] = '{"blocks": 5, "entityMap": {}}' }
      stub_v4(276) { |d| d['payload']['description'] = '{"blocks": [], "entityMap": "x"}' }
      stub_v4(277) { |d| d['payload']['materials_text'] = JSON.parse(draft('x')) } # an object, not a string
      stub_v4(274) do |d| # a table beyond MAX_TABLE_CELLS
        d['payload']['steps'][0]['step'] = ObtPioFixture.json([ObtPioFixture.atomic(0)],
                                                              0 => ObtPioFixture.entity('tables', 'data' => Array.new(101) { Array.new(100, 'x') }))
      end
      stub_v4(28) { |d| d['payload']['steps'][0]['cases'] = { 'first_step_guid' => 'X' } }
      stub_v4(29) do |d|
        d['payload']['published_on'] = nil
        d['payload']['created_on'] = nil
      end
      stub_request(:get, v4_url(278)).to_return(status: 200, headers: json_headers, body: ObtPioFixture.answer(279).to_json) # another protocol
      %w(27 271 272 273 274 275 276 277 278 28 29).each do |id|
        show(id)
        expect(response).to have_http_status(:bad_request), "id #{id}"
      end
    end

    it 'refuses protocols with step cases (branches) and broken step chains' do
      stub_v4(21) { |d| d['payload']['steps'][0]['cases'] = [{ 'title' => 'case 1', 'first_step_guid' => 'X' }] }
      stub_v4(22) { |d| d['payload']['steps'][0]['previous_guid'] = nil } # two roots
      stub_v4(23) { |d| d['payload']['steps'] << d['payload']['steps'][1].dup } # duplicate guid
      stub_v4(24) do |d| # orphan cycle: C and a new D point at each other
        d['payload']['steps'] << d['payload']['steps'][0].merge('guid' => 'D', 'previous_guid' => 'C0000000000000000000000000000003')
        d['payload']['steps'][0]['previous_guid'] = 'D'
      end
      stub_v4(25) { |d| d['payload']['steps'] << d['payload']['steps'][0].merge('guid' => 'E') } # two successors of B
      stub_v4(26) { |d| d['payload']['steps'] = [] }
      %w(21 22 23 24 25 26).each do |id|
        show(id)
        expect(response).to have_http_status(:bad_request), "id #{id}"
      end
    end

    it 'refuses another source and anything but a numeric id, without a request' do
      show('424242', source: 'other/v9')
      expect(response).to have_http_status(:bad_request)
      ['obt-synthetic-plasmid-check-abc123', '../x', '1/2', '1?x=1', '0', '0123', '1' * 13, '', ' 1', '1 '].each do |id|
        show(id)
        expect(response).to have_http_status(:bad_request), id.inspect
      end
      get :show, params: { team_id: team.id, protocol_source: 'protocolsio/v3', protocol_id: ['1'] }, format: :json
      expect(response).to have_http_status(:bad_request)
      expect(requests_made).to eq 0
    end

    it 'keeps a rendering or cleaning defect a server error' do
      stub_v4(31)
      allow(PIO).to receive(:clean_preview).and_raise(NoMethodError, 'cleaning defect')
      expect { show('31') }.to raise_error(NoMethodError, 'cleaning defect')
    end

    it 'refuses a non-member of the team without using the token' do
      show('424242', team_id: other_team.id)
      expect(response).to have_http_status(:forbidden)
      expect(requests_made).to eq 0
    end

    it 'is closed without the token' do
      without_token
      show('424242')
      expect(response).to have_http_status(:forbidden)
    end
  end

  describe 'GET new (v4 detail) and the import round trip' do
    it 'builds from one v4 request, then imports what the form carries; images copied into SciNote, nothing else fetched' do
      images = stub_fixture_images
      params = converted
      expect(params[:protocol]['name']).to eq 'OBT synthetic plasmid check'
      expect(params[:protocol]['authors']).to eq 'Ada Fictional, Bo Placeholder'
      expect(params[:obt_pio_images]).to be_present
      blobs = ActiveStorage::Blob.count
      protocol = nil
      expect { protocol = import(params) }.to change(Protocol, :count).by(1)
      expect(response).to have_http_status(:success)
      expect(images.values).to all(have_been_requested.once)
      expect(requests_made).to eq 2
      expect(a_request(:get, %r{protocols\.io/files}).with { |r| r.headers.key?('Authorization') }).not_to have_been_made

      steps = protocol.steps.order(:position)
      expect(steps.map(&:name)).to eq ['Step 1: Preparation', 'Step 1.1: Preparation', 'Step 2']
      expect(steps.sum { |s| s.tables.count }).to eq 0
      expect(steps.sum { |s| s.assets.count }).to eq 0
      text = step_texts(protocol)
      expect(text[0]).to include('Thaw the', '<strong>synthetic buffer </strong>', '<em><strong>QX</strong></em>', 'title="Amount"',
                                 '25 µL', 'On ice', '<sub>2</sub>', '<sup>-3</sup>', '<ol><li>First instruction<ol><li>Nested',
                                 '<ul><li>Loose bullet', 'href="https://www.protocols.io/files/obt-synthetic.pdf"',
                                 'href="https://example.org/obt"', '[image: Foreign figure]', '[image: Signed figure]',
                                 '<figcaption><p>Gel caption line one.</p><p>Gel caption line two.</p></figcaption>', 'data-mce-token=')
      expect(text[0]).not_to include('evil.example', 'notes.html', '#top', 'javascript:', 'obtsig123', 'files.protocols.io/files/obt-gel')
      expect(text[1]).to include('1000 x g, 4 °C, 5 min', '500 x g<', '1 h 1 min 1 s', 'Overnight', 'Storage: -20 °C', '0.5 µM',
                                 'Synthetic reagent QX</a> (Fictional Supplies, cat. QX-7)', 'Private reagent<', '<li>Keep cold')
      expect(text[1]).not_to include('Hidden vendor', 'PR-1', '987654')
      expect(text[1]).not_to match(%r{,\s*(,|</span>)}) # no dangling separators (centrifuge without temperature / duration)
      expect(text[2]).to include('<thead><tr><th>Dilution</th>', '<strong>10^-3</strong>', '5 µL<br>then mix', 'colspan="3"',
                                 'Table one legend.', 'pH &lt; 7 &amp; T &gt; 4', '&lt;script&gt;', '=SUM(A1:A2)',
                                 "<pre>line one of code\n    indented line two</pre>", "obt-tool --flag\n  --second",
                                 '<strong>Note</strong>', '<strong>Safety information</strong>', '<strong>Expected result</strong>',
                                 'Software: obt-tool 1.2 (Linux)', 'A synthetic paper. J Synth (2024).',
                                 'href="https://doi.org/10.0000/obt.synthetic"', 'href="https://content.protocols.io/files/obt-sheet.xls"',
                                 'File: obt-signed.xls', 'Go to step 1: Thaw again', '[protocols.io smartcomponent not imported]',
                                 '[protocols.io item not imported]', 'Video: <a href="https://content.protocols.io/files/obt-video.mp4"',
                                 'Result legend.')
      expect(text[2]).not_to include('obtsig456', '%s', '{"blocks', '<nil>')
      # copied images: SciNote TinyMceAssets on their step text, one blob per URL, displayed from SciNote
      gel = steps[0].step_texts.first
      result = steps[2].step_texts.first
      [gel, result].each do |st|
        assets = TinyMceAsset.where(object: st)
        expect(assets.count).to eq 1
        expect(assets.first).to have_attributes(saved: true, team_id: team.id)
        expect(assets.first.image).to be_attached
        expect(st.text).to include("data-mce-token=\"#{Base62.encode(assets.first.id)}\"")
        shown = displayed(st)
        expect(shown).to include('/rails/active_storage/')
        expect(shown).not_to include('protocols.io/files/obt-gel', 'protocols.io/files/obt-result')
      end
      expect(ActiveStorage::Blob.count).to eq blobs + 2
      expect(protocol.description).to include('Imported from protocols.io', 'href="https://www.protocols.io/view/obt-synthetic-plasmid-check-xyz789/v2"',
                                              'version v2', 'href="https://doi.org/10.17504/protocols.io.obtsynth/v2"',
                                              'A synthetic protocol used only in tests.', 'Second paragraph', '<h3>Materials</h3>',
                                              '<td>Buffer A</td><td>10 mL</td>', 'Wear gloves.', 'Synthetic reference list.',
                                              'Synthetic buffer QX — Fictional Supplies, cat. SQX-1', 'Synthetic warning text.')
      expect(protocol.description).not_to include('Hidden reagent', 'default_protocol.png', 'Acknowledgements', 'Guidelines')
      expect(Activity.where(type_of: :import_protocol_in_repository_from_protocols_io, subject: protocol)).to exist
      # what core shows keeps the structure (tables, lists, chips, boxes, code)
      shown = displayed(steps[2].step_texts.first)
      expect(shown).to include('<table', '<thead>', '<pre>', 'background-color', '<strong>Note</strong>')
    end

    it 'marks images it cannot copy and goes on (refused types, sizes, answers, limits), purging what it stored' do
      animated = png.b.dup.insert(png.b.index('IDAT') - 4, "\x00\x00\x00\x08acTL#{"\x00" * 12}".b)
      wide = Vips::Image.black(20_000, 2).pngsave_buffer
      gif = 'GIF89a'.b + ("\x00" * 40).b
      cases = { 'gif' => [gif, {}], 'animated' => [animated, {}], 'wide' => [wide, {}], '404' => ['', { status: 404 }],
                '302' => ['', { status: 302, headers: { 'Location' => 'https://evil.example/x.png' } }],
                'big' => ['x' * (OpenbenchTaskLayout::NoteImages::MAX_BYTES + 1), {}] }
      cases.each do |label, (body, opts)|
        WebMock.reset!
        evil = stub_request(:get, %r{evil\.example})
        stub_v4(424_242) do |d|
          d['payload']['steps'][1]['step'] = ObtPioFixture.json([ObtPioFixture.atomic(0)],
                                                                0 => ObtPioFixture.entity('image', 'source' => "https://files.protocols.io/files/#{label}.png",
                                                                                                   'original_name' => "#{label} figure"))
        end
        stub_image("https://files.protocols.io/files/#{label}.png", body, **opts.slice(:status), headers: opts[:headers] || {})
        stub_image('https://content.protocols.io/files/obt-result.jpg', jpeg)
        build('424242')
        html = JSON.parse(response.body)['html']
        params = { team_id: team.id, source: 'protocolsio/v3', obt_pio_images: form_value(html, 'obt_pio_images'),
                   protocol: %w(name authors published_on protocol_type description steps).index_with { |f| form_value(html, "protocol[#{f}]") } }
        blobs = ActiveStorage::Blob.count
        protocol = import(params)
        expect(response).to have_http_status(:success), label
        first = step_texts(protocol)[0]
        expect(first).to include("[Image not imported: #{label} figure]", "href=\"https://files.protocols.io/files/#{label}.png\""), label
        expect(TinyMceAsset.where(object: protocol.steps.order(:position).first.step_texts.first)).to be_empty
        expect(ActiveStorage::Blob.count).to eq(blobs + 1), label # only the result image
        expect(evil).not_to have_been_requested
      end
    end

    it 'downloads only images of this conversion (signed list bound to team and user), never from a non-public address' do
      stub_fixture_images
      params = converted
      other = stub_image('https://files.protocols.io/files/other.png', png)
      steps = JSON.parse(params[:protocol]['steps'])
      steps[0]['description'] += '<img src="https://files.protocols.io/files/other.png" alt="Injected">'
      import(params.deep_merge(protocol: { 'steps' => steps.to_json }))
      expect(response).to have_http_status(:success)
      expect(other).not_to have_been_requested
      expect(Protocol.last.steps.order(:position).first.step_texts.first.text).to include('[Image not imported: Injected]')
      # a token for another team or user, or a forged one: nothing downloaded
      WebMock.reset_executed_requests!
      forged = PIO::Images.verifier.generate(JSON.generate('t' => other_team.id, 'u' => user.id, 'urls' => ['https://files.protocols.io/files/obt-gel.png']),
                                             purpose: :import)
      [forged, 'garbage', nil].each do |token|
        import(params.merge(obt_pio_images: token))
        expect(response).to have_http_status(:success)
      end
      expect(requests_made).to eq 0
      # non-public resolution
      allow(PIO::Images).to receive(:resolve).and_call_original
      allow(Addrinfo).to receive(:getaddrinfo).and_return([Addrinfo.tcp('93.184.216.34', 443), Addrinfo.tcp('10.0.0.5', 443)])
      import(params)
      expect(response).to have_http_status(:success)
      expect(requests_made).to eq 0
      expect(PIO::Images.public_ip?('93.184.216.34')).to be true
      %w(127.0.0.1 10.1.2.3 172.16.0.1 192.168.1.1 169.254.169.254 100.64.0.1 0.0.0.0 ::1 fc00::1 fe80::1 ::ffff:127.0.0.1 224.0.0.1 nonsense)
        .each { |a| expect(PIO::Images.public_ip?(a)).to be(false), a }
    end

    it 'caps images per import: distinct URLs, occurrences and total bytes (failed transfers count too)' do
      stub_fixture_images
      params = converted
      stub_const('OpenbenchTaskLayout::ProtocolsIo::Images::MAX_URLS', 1)
      protocol = import(params)
      texts = step_texts(protocol)
      expect(texts[0]).to include('data-mce-token') # the first image
      expect(texts[2]).to include('[Image not imported: Result plot]')
      stub_const('OpenbenchTaskLayout::ProtocolsIo::Images::MAX_URLS', 30)
      stub_const('OpenbenchTaskLayout::ProtocolsIo::Images::MAX_OCCURRENCES', 1)
      WebMock.reset_executed_requests!
      texts = step_texts(import(params))
      expect(texts[2]).to include('[Image not imported: Result plot]')
      expect(requests_made).to eq 1 # nothing new downloaded past the cap
      stub_const('OpenbenchTaskLayout::ProtocolsIo::Images::MAX_OCCURRENCES', 60)
      # a refused transfer (not an image) still uses the byte budget: the next image is not downloaded
      stub_const('OpenbenchTaskLayout::ProtocolsIo::Images::MAX_TOTAL', 1_000)
      stub_image('https://files.protocols.io/files/obt-gel.png', 'z' * 1_000)
      WebMock.reset_executed_requests!
      texts = step_texts(import(params))
      expect(texts[0]).to include('[Image not imported: Gel image]')
      expect(texts[2]).to include('[Image not imported: Result plot]')
      expect(requests_made).to eq 1
      stub_image('https://files.protocols.io/files/obt-gel.png', png)
      stub_const('OpenbenchTaskLayout::ProtocolsIo::Images::MAX_TOTAL', png.bytesize + 10)
      texts = step_texts(import(params))
      expect(texts[0]).to include('data-mce-token')
      expect(texts[2]).to include('[Image not imported: Result plot]')
    end

    it 'keeps the image phase within its deadline (slow resolution or a stalled decode) and frees the phase' do
      stub_const('OpenbenchTaskLayout::ProtocolsIo::Images::BUDGET', 1.0)
      stub_fixture_images
      params = converted
      allow(PIO::Images).to receive(:resolve) { sleep 3 }
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      protocol = import(params)
      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 2.5
      expect(step_texts(protocol)[0]).to include('[Image not imported: Gel image]')
      allow(PIO::Images).to receive(:resolve).and_return('93.184.216.34')
      allow(OpenbenchTaskLayout::NoteImages).to receive(:inspect!) { sleep 3 }
      protocol = import(params)
      expect(step_texts(protocol)[0]).to include('[Image not imported: Gel image]')
      allow(OpenbenchTaskLayout::NoteImages).to receive(:inspect!).and_call_original
      keys = []
      allow_any_instance_of(ActiveStorage::Blob).to receive(:upload_without_unfurling).and_wrap_original do |m, *args|
        keys << m.receiver.key
        m.call(*args)
        sleep 3 # stalled after writing
      end
      blobs = ActiveStorage::Blob.count
      protocol = import(params)
      expect(step_texts(protocol)[0]).to include('[Image not imported: Gel image]')
      expect(keys.map { |k| ActiveStorage::Blob.service.exist?(k) }).to all(be false)
      expect(ActiveStorage::Blob.count).to eq blobs
      expect(PIO::Images::PHASE).not_to be_locked
    end

    it 'answers 429 while another import copies images, and binds within the team quota' do
      stub_fixture_images
      params = converted
      PIO::Images::PHASE.lock
      begin
        expect { post :create, params: params, format: :json }.not_to change(Protocol, :count)
        expect(response).to have_http_status(:too_many_requests)
      ensure
        PIO::Images::PHASE.unlock
      end
      allow(OpenbenchTaskLayout::NoteImages).to receive(:team_bytes_limit).and_return(1)
      blobs = ActiveStorage::Blob.count
      protocol = import(params)
      expect(response).to have_http_status(:success)
      expect(step_texts(protocol)[0]).to include('Image not imported (team image storage is full): Gel image',
                                                 'href="https://files.protocols.io/files/obt-gel.png"')
      expect(ActiveStorage::Blob.count).to eq blobs
    end

    it 'rolls the whole import back when binding fails, and purges the staged images' do
      stub_fixture_images
      params = converted
      blobs = ActiveStorage::Blob.count
      assets = TinyMceAsset.count
      keys = []
      allow_any_instance_of(ActiveStorage::Blob).to receive(:upload_without_unfurling).and_wrap_original do |m, *args|
        keys << m.receiver.key
        m.call(*args)
      end
      calls = 0
      allow(TinyMceAsset).to receive(:create!).and_wrap_original do |m, *args, **kw|
        (calls += 1) == 2 ? raise(ActiveRecord::RecordInvalid, TinyMceAsset.new) : m.call(*args, **kw)
      end
      expect { post :create, params: params, format: :json }.not_to change(Protocol, :count)
      expect(response).to have_http_status(:bad_request)
      expect(JSON.parse(response.body)).to have_key('validation_errors')
      expect(TinyMceAsset.count).to eq assets
      expect(ActiveStorage::Blob.count).to eq blobs
      expect(keys.size).to eq 2
      expect(keys.map { |k| ActiveStorage::Blob.service.exist?(k) }).to all(be false)
      expect(Step.where(name: 'Step 1: Preparation', protocol: Protocol.where(name: 'OBT synthetic plasmid check'))).to be_empty
    end

    it 'refuses at conversion when the form actually rendered (all fields, signed image list included) is over the limit' do
      stub_v4(74)
      normalized = PIO.normalize(ObtPioFixture.payload(74), 'x')[:protocol]
      steps_json = normalized[:steps].map { |st| { name: st[:name], description: st[:description][:obt_html], position: st[:position] } }.to_json
      estimate = PIO.form_bytes(steps_json, normalized[:description][:obt_html], normalized[:name], normalized[:authors])
      stub_const('OpenbenchTaskLayout::ProtocolsIo::MAX_FORM_BYTES', estimate + 50) # passes the estimate, not the real form
      build('74')
      expect(response).to have_http_status(:bad_request)
      expect(response.body).to include(PIO::INVALID_IMPORT)
    end

    it 'refuses at conversion a protocol too large for the form or for one step' do
      big = ObtPioFixture.paragraphs(*Array.new(40) { "#{'é' * 15_000} z" })
      stub_v4(71) { |d| d['payload']['steps'].each { |s| s['step'] = big } }
      build('71')
      expect(response).to have_http_status(:bad_request)
      stub_v4(72) { |d| d['payload']['steps'][0]['step'] = ObtPioFixture.paragraphs('x' * (Constants::RICH_TEXT_MAX_LENGTH + 10)) }
      build('72')
      expect(response).to have_http_status(:bad_request)
      stub_v4(73) { |d| d['payload']['steps'][0]['step'] = ObtPioFixture.paragraphs("#{'é' * 250_000}\n" * 2) }
      build('73')
      expect(response).to have_http_status(:success)
    end

    it 'gives a private and a nonexistent protocol the same answer' do
      stub_v4(43) { |d| d['payload']['public'] = false }
      stub_request(:get, v4_url(44)).to_return(status: 400, body: { status_code: 1, status_text: 'not found' }.to_json,
                                               headers: json_headers)
      bodies = %w(43 44).map do |id|
        build(id)
        expect(response).to have_http_status(:bad_request)
        response.body
      end
      expect(bodies.uniq.size).to eq 1
    end

    it 'uses created_on without published_on, and refuses a protocol with neither' do
      stub_v4(41) { |d| d['payload'].delete('published_on') }
      build('41')
      expect(response).to have_http_status(:success)
      stub_v4(42) do |d|
        d['payload']['published_on'] = 0
        d['payload']['created_on'] = 'yesterday'
      end
      build('42')
      expect(response).to have_http_status(:bad_request)
    end

    it 'maps upstream errors to typed 400 answers with a fixed message (one request each, nothing upstream shown)' do
      text = { 'Content-Type' => 'text/plain' }
      cases = {
        51 => [{ status: 429, body: 'Too many requests', headers: text }, 'rate_limited'],
        52 => [{ status: 400, body: { status_code: 1266, status_text: PIO_SENTINEL }.to_json, headers: json_headers }, 'rate_limited'],
        53 => [{ status: 400, body: { status_code: 1218, status_text: PIO_SENTINEL }.to_json, headers: json_headers }, 'invalid_token'],
        54 => [{ status: 400, body: { status_code: 1219, status_text: PIO_SENTINEL }.to_json, headers: json_headers }, 'token_expires'],
        55 => [{ status: 403, body: "suspended #{PIO_SENTINEL}", headers: text }, 'api_response_error'],
        56 => [{ status: 200, body: "<?xml version=\"1.0\"?><a>#{PIO_SENTINEL}</a>", headers: { 'Content-Type' => 'application/xml' } },
               'api_response_error'],
        57 => [{ status: 200, body: '{"status_code": 0, "payload": ', headers: json_headers }, 'api_response_error'],
        58 => [{ status: 200, body: { status_code: 0, payload: PIO_SENTINEL }.to_json, headers: json_headers }, 'api_response_error'],
        59 => [{ status: 200, body: { status_code: 7, status_text: PIO_SENTINEL }.to_json, headers: json_headers }, 'api_response_error'],
        60 => [{ status: 301, headers: { 'Location' => 'https://evil.example/steal' } }, 'api_response_error'],
        62 => [{ status: 200, body: 'x' * (PIO::MAX_DETAIL_BYTES + 1), headers: json_headers }, 'too_large']
      }
      other = stub_request(:get, %r{\Ahttps://evil\.example/})
      logs = captured_logs do
        cases.each do |id, (answer, key)|
          stub = stub_request(:get, v4_url(id)).to_return(answer)
          build(id.to_s)
          expect(response).to have_http_status(:bad_request), "id #{id}"
          expect(JSON.parse(response.body)['errors']).to have_key(key), "id #{id}: #{response.body}"
          expect(response.body).not_to include(PIO_SENTINEL)
          expect(stub).to have_been_requested.once
        end
      end
      expect(other).not_to have_been_requested
      expect(logs).not_to include(PIO_SENTINEL)
      expect(logs).not_to include('obt-dummy-bearer')
    end

    it 'logs a transport failure by class only' do
      stub_request(:get, v4_url(61)).to_raise(Net::HTTPBadResponse.new("wrong status line: #{PIO_SENTINEL}"))
      logs = captured_logs { build('61') }
      expect(response).to have_http_status(:bad_request)
      expect(response.body).not_to include(PIO_SENTINEL)
      expect(logs).to include('Net::HTTPBadResponse')
      expect(logs).not_to include(PIO_SENTINEL)
    end

    it 'never writes the bearer to the logs' do
      stub_v4(424_242)
      logs = captured_logs { build('424242') }
      expect(logs).to include('/api/v4/protocols/424242')
      expect(logs).not_to include('obt-dummy-bearer')
    end

    it 'keeps a local failure (outside the protocols.io client) a server error, not an upstream 400' do
      stub_v4(424_242)
      allow(controller).to receive(:render_to_string).and_raise(NoMethodError, 'local template defect')
      expect { build('424242') }.to raise_error(NoMethodError, 'local template defect')
    end

    it 'refuses anything but a numeric id without a request' do
      ['1/../x', '1?x=1', '1#x', '..', '1 2', 'obt-synthetic-plasmid-check-abc123', '', '0', '1' * 13].each do |id|
        build(id)
        expect(response).to have_http_status(:bad_request), id.inspect
      end
      expect(requests_made).to eq 0
    end

    it 'refuses a non-member of the team without using the token' do
      build('424242', team_id: other_team.id)
      expect(response).to have_http_status(:forbidden)
      expect(requests_made).to eq 0
    end

    it 'is closed without the token' do
      without_token
      build('424242')
      expect(response).to have_http_status(:forbidden)
    end
  end

  describe 'GET index (v3 search and latest publications)' do
    let(:list) { file_fixture('protocol_importers/protocols_io/v3/protocols.json').read }

    def search(team_id: team.id, key: 'PCR')
      get :index, params: { team_id: team_id, protocol_source: 'protocolsio/v3', key: key }
    end

    it 'renders cards whose preview id is the numeric id the import uses' do
      stub_request(:get, PIO_API).to_return(status: 200, body: list, headers: json_headers)
      ['PCR', ''].each do |key|
        search(key: key)
        expect(response).to have_http_status(:success)
        html = JSON.parse(response.body)['html']
        expect(html).to match(/data-show-protocol-id=["']22532["']/)
        expect(html).to match(/data-id=["']22532["']/)
        expect(html).not_to include('producing-rooted-cassava-plantlets-for-use-in-pot-z9cf92w')
      end
    end

    it 'sends the search, sort and page only, nothing from SciNote (no team id)' do
      api = stub_request(:get, PIO_API).with { |r| @query = r.uri.query_values }
                                       .to_return(status: 200, body: list, headers: json_headers)
      get :index, params: { team_id: team.id, protocol_source: 'protocolsio/v3', key: 'PCR', page_id: 1, sort_by: 'oldest' }
      expect(response).to have_http_status(:success)
      expect(api).to have_been_requested.once
      expect(@query).to include('key' => 'PCR', 'page_id' => '1', 'order_field' => 'date', 'order_dir' => 'asc')
      expect(@query.keys).to match_array %w(filter key order_field order_dir page_size page_id fields)
    end

    it 'maps v3 answers through the same checker (fixed messages, no redirects)' do
      other = stub_request(:get, %r{\Ahttps://evil\.example/})
      cases = [
        [{ status: 302, headers: { 'Location' => 'https://evil.example/steal' } }, 'api_response_error'],
        [{ status: 200, body: '{"items": [', headers: json_headers }, 'api_response_error'],
        [{ status: 200, body: '{"items": 5, "status_code": 0}', headers: json_headers }, nil],
        [{ status: 200, body: '{"status_code": 0}', headers: json_headers }, nil],
        [{ status: 400, body: { status_code: 1219, error_message: PIO_SENTINEL }.to_json, headers: json_headers }, 'token_expires'],
        [{ status: 400, body: { status_code: 1266, error_message: PIO_SENTINEL }.to_json, headers: json_headers }, 'rate_limited'],
        [{ status: 400, body: { status_code: 1, error_message: PIO_SENTINEL }.to_json, headers: json_headers }, 'missing_or_empty_parameters'],
        [{ status: 429, body: 'slow down', headers: { 'Content-Type' => 'text/plain' } }, 'rate_limited']
      ]
      logs = captured_logs do
        cases.each do |answer, key|
          WebMock.reset_executed_requests!
          api = stub_request(:get, PIO_API).to_return(answer)
          search
          expect(response).to have_http_status(:bad_request), answer.inspect
          expect(JSON.parse(response.body)['errors']).to have_key(key) if key
          expect(response.body).not_to include(PIO_SENTINEL)
          expect(api).to have_been_requested.once
        end
      end
      expect(other).not_to have_been_requested
      expect(logs).not_to include(PIO_SENTINEL)
    end

    it 'logs a transport failure by class only' do
      stub_request(:get, PIO_API).to_raise(Net::HTTPBadResponse.new("wrong status line: #{PIO_SENTINEL}"))
      logs = captured_logs { search }
      expect(response).to have_http_status(:bad_request)
      expect(response.body).not_to include(PIO_SENTINEL)
      expect(logs).not_to include(PIO_SENTINEL)
    end

    it 'refuses a non-member of the team without using the token' do
      search(team_id: other_team.id)
      expect(response).to have_http_status(:forbidden)
      expect(requests_made).to eq 0
    end

    it 'is closed without the token, without a request' do
      without_token
      search
      expect(response).to have_http_status(:forbidden)
      expect(requests_made).to eq 0
    end
  end
end

describe OpenbenchTaskLayout::ProtocolsIo::Draft::Renderer, type: :model do
  let(:units) { ObtPioFixture::UNITS }
  let(:renderer) { described_class.new(units: units, steps_by_guid: { 'G1' => '4.2' }) }
  let(:f) { ObtPioFixture }

  def render(blocks, map = {})
    PIO.sanitize_import(renderer.render(f.json(blocks, map)))
  end

  it 'renders block types: paragraphs, empty blocks, headers, alignment, quotes, grouped code, nested lists, unknown types' do
    html = render([f.block('One'), f.block(''), f.block('Title', type: 'header-one'), f.block('Deep', type: 'header-six'),
                   f.block('Right', type: 'align-right'), f.block('Quoted', type: 'blockquote'),
                   f.block('a = 1', type: 'code-block'), f.block('  b = 2', type: 'code-block'),
                   f.block('u1', type: 'unordered-list-item'), f.block('u2', type: 'unordered-list-item', depth: 1),
                   f.block('u3', type: 'unordered-list-item', depth: 3), f.block('o1', type: 'ordered-list-item'),
                   f.block('odd', type: 'mystery')])
    expect(html).to include('<p>One</p><p><br></p><h3>Title</h3><h6>Deep</h6><p style="text-align: right;">Right</p>')
      .or include('<p>One</p><p><br></p><h3>Title</h3><h6>Deep</h6><p style="text-align: right">Right</p>')
    expect(html).to include('<blockquote><p>Quoted</p></blockquote>', "<pre>a = 1\n  b = 2</pre>",
                            '<ul><li>u1<ul><li>u2<ul><li>u3</li></ul></li></ul></li></ul><ol><li>o1</li></ol>', '<p>odd</p>')
    expect(renderer.unknown).to eq ['block:mystery']
  end

  it 'applies styles by code point offsets, overlapping links and bold, and escapes text' do
    text = '🧪🧬 bold <b>link</b> & tail'
    html = render([f.block(text, styles: [%w(bold bold), ['BOLD', 'link'], %w(SUPERSCRIPT tail), %w(code &)],
                           entities: [[0, '<b>link</b>']])],
                  0 => f.entity('LINK', 'url' => 'https://example.org/l'))
    expect(html).to eq '<p>🧪🧬 <strong>bold</strong> <a href="https://example.org/l">&lt;b&gt;<strong>link</strong>&lt;/b&gt;</a> ' \
                       '<code>&amp;</code> <sup>tail</sup></p>'
  end

  it 'ignores broken ranges and missing entities, keeping the text' do
    blocks = [{ 'type' => 'unstyled', 'text' => 'Keep all of this',
                'inlineStyleRanges' => [{ 'style' => 'bold', 'offset' => -1, 'length' => 3 }, { 'style' => 'bold', 'offset' => 'x', 'length' => 2 },
                                        { 'style' => 'bold', 'offset' => 100, 'length' => 2 }, { 'style' => 'italic', 'offset' => 12, 'length' => 99 }],
                'entityRanges' => [{ 'key' => 7, 'offset' => 0, 'length' => 4 }, { 'key' => nil, 'offset' => 5, 'length' => 3 }, 'junk'] }]
    html = PIO.sanitize_import(renderer.render({ 'blocks' => blocks, 'entityMap' => [] }.to_json))
    expect(html).to include('Keep', 'all of <em>this</em>')
  end

  it 'refuses documents that are not Draft.js, and charges one budget across documents' do
    ['[1]', '"x"', '{"blocks": {}}', '{"blocks": [], "entityMap": 5}', '{bad'].each do |raw|
      expect { renderer.render(raw) }.to raise_error(ProtocolImporters::ProtocolsIo::V3::NormalizerError), raw
    end
    expect(renderer.render(nil)).to eq ''
    expect(renderer.render('{"blocks":null,"entityMap":null}')).to eq ''
    small = described_class.new(budget: OpenbenchTaskLayout::ProtocolsIo::Draft::Budget.new(5_000))
    doc = f.json(Array.new(20) { f.block('x' * 100) })
    small.render(doc)
    expect { 3.times { small.render(doc) } }.to raise_error(ProtocolImporters::ProtocolsIo::V3::NormalizerError)
    markers = f.json(Array.new(400) { { 'type' => 'atomic', 'text' => ' ', 'entityRanges' => [] } })
    expect { described_class.new(budget: OpenbenchTaskLayout::ProtocolsIo::Draft::Budget.new(1_000_000, 20_000)).render(markers) }
      .to raise_error(ProtocolImporters::ProtocolsIo::V3::NormalizerError)
    dense = f.json([f.block('y' * 2000, styles: Array.new(2000) { |i| ['bold', 'y' * (i % 50 + 1)] })])
    expect { described_class.new(budget: OpenbenchTaskLayout::ProtocolsIo::Draft::Budget.new(3_000)).render(dense) }
      .to raise_error(ProtocolImporters::ProtocolsIo::V3::NormalizerError)
  end

  it 'renders quantities as accessible chips (text readable without colour, unit names from the payload)' do
    map = { 0 => f.entity('amount', 'amount' => '5', 'unit' => '1'), 1 => f.entity('amount', 'amount' => '5', 'unit' => 999),
            2 => f.entity('temperature', 'temperature' => '20', 'unit' => 32), 3 => f.entity('duration', 'duration' => 59),
            4 => f.entity('duration', 'duration' => 0), 5 => f.entity('duration', 'duration' => 90_061),
            6 => f.entity('centrifuge', 'centrifuge' => '300', 'unit' => 34, 'temperature' => '', 'duration' => 0),
            7 => f.entity('concentration', 'concentration' => '1', 'unit' => 29, 'label' => 'Final') }
    text = 'a b c d e f g h'
    html = render([f.block(text, entities: [[0, 'a'], [1, 'b'], [2, 'c'], [3, 'd'], [4, 'e'], [5, 'f'], [6, 'g'], [7, 'h']])], map)
    texts = Nokogiri::HTML5.fragment(html).css('span').map { |s| [s['title'], s.text] }
    expect(texts).to eq [['Amount', '5 µL'], [nil, '[protocols.io amount not imported]'], ['Temperature', 'Room temperature'],
                         ['Duration', '59 s'], [nil, '[protocols.io duration not imported]'], ['Duration', '1 d 1 h 1 min 1 s'],
                         ['Centrifuge', '300 x g'], ['Concentration', 'Final: 1 µM']]
    expect(html).not_to include('°C,', ', ,')
    chip = Nokogiri::HTML5.fragment(html).at_css('span[title="Amount"]')
    expect(chip['style']).to include('border: 1px solid', 'color: #1f2937', 'nowrap')
  end

  it 'renders tables: printData or data, padding, headers, merges over blank cells only, both meta formats, legends, limits' do
    table = lambda do |data|
      PIO.sanitize_import(renderer.render(f.json([f.atomic(0)], 0 => f.entity('tables', data))))
    end
    html = table.call('data' => [%w(a b), ['c']], 'printData' => [%w(A B), ['C']], 'colTitles' => ['T1', ''],
                      'cellsMeta' => { 'B_2' => { 'className' => '_dt-bold _dt-h-right' } })
    expect(html).to include('<th>T1</th><th></th>', '<td>A</td><td>B</td>', '<td>C</td><td style="text-align: right"></td>')
    expect(table.call('data' => [%w(a b)], 'printData' => [['a']])).to include('<td>a</td><td>b</td>') # other dimensions -> data
    expect(table.call('data' => [%w(a b)], 'colTitles' => %w(A B))).not_to include('<th>') # default titles
    expect(table.call('data' => [%w(a b)], 'printData' => [['', '']])).to include('<td>a</td><td>b</td>') # blank printData -> data
    expect(table.call('data' => [%w(a b)], 'cellsMeta' => { '0_1' => '_dt-bold' })).to include('<td><strong>b</strong></td>')
    merged = table.call('data' => [['x', ''], ['', '']], 'mergeCells' => { 'A1' => [2, 2] })
    expect(merged).to include('<td colspan="2" rowspan="2">x</td>')
    expect(merged.scan('<td').size).to eq 1
    kept = table.call('data' => [%w(x y)], 'mergeCells' => [{ 'row' => 0, 'col' => 0, 'rowspan' => 1, 'colspan' => 2 }])
    expect(kept).to include('<td>x</td><td>y</td>')
    out_of_bounds = table.call('data' => [['x', '']], 'mergeCells' => [{ 'row' => 0, 'col' => 0, 'rowspan' => 5, 'colspan' => 2 }])
    expect(out_of_bounds.scan('<td').size).to eq 2
    legend = table.call('data' => [['x']], 'legend' => f.json([f.block('L1'), f.block('L2')]))
    expect(legend).to include('<figcaption><p>L1</p><p>L2</p></figcaption>')
    expect(table.call('data' => [[{ 'x' => 1 }]])).to include('[protocols.io table not imported]')
    expect { table.call('data' => Array.new(10_001) { ['x'] }) }.to raise_error(ProtocolImporters::ProtocolsIo::V3::NormalizerError)
  end

  it 'renders boxes with a visible label, nested to a depth cap, and images only from the file hosts' do
    inner = f.doc([f.block('Inner'), f.atomic(0)], 0 => f.entity('notes', f.doc([f.block('Deeper'), f.atomic(0)],
                                                                                0 => f.entity('notes', f.doc([f.block('Deepest')])))))
    html = PIO.sanitize_import(renderer.render(f.json([f.atomic(0)], 0 => f.entity('safety', inner))))
    expect(html).to include('<strong>Safety information</strong>', 'Inner', '<strong>Note</strong>', 'Deeper', 'nested too deep')
    expect(html).not_to include('Deepest')
    expect(Nokogiri::HTML5.fragment(html).at_css('div')['style']).to include('border-left: 4px solid')
    imgs = { 0 => f.entity('image', 'source' => 'https://content.protocols.io:443/files/a.jpg', 'original_name' => 'a'),
             1 => f.entity('image', 'source' => 'http://content.protocols.io/files/b.jpg', 'original_name' => 'b'),
             2 => f.entity('image', 'source' => 'https://content.protocols.io.evil.example/c.jpg', 'original_name' => 'c'),
             3 => f.entity('image', 'source' => 'https://user@files.protocols.io/d.jpg', 'original_name' => 'd'),
             4 => f.entity('image', 'source' => 'https://FILES.protocols.io./e.jpg', 'original_name' => 'e') }
    html = PIO.sanitize_import(renderer.render(f.json(Array.new(5) { |i| f.atomic(i) }, imgs)))
    expect(Nokogiri::HTML5.fragment(html).css('img').map { |i| i['alt'] }).to eq %w(a e)
    expect(html).to include('[image: b]', '[image: c]', '[image: d]')
  end

  it 'shows markers for unusable components without refusing the protocol (bad bodies, legends, atomic blocks, values)' do
    map = { 0 => f.entity('notes', { 'blocks' => 5 }), 1 => f.entity('image', 'source' => 'https://files.protocols.io/x.png',
                                                                           'original_name' => 'x', 'legend' => '{bad'),
            2 => f.entity('temperature', 'temperature' => '', 'unit' => 10),
            3 => f.entity('reagents', 'name' => 'Secret', 'url' => 'https://example.org/r', 'is_public' => false) }
    atomic_without_range = { 'type' => 'atomic', 'text' => 'placeholder', 'entityRanges' => [] }
    html = render([f.atomic(0), f.atomic(1), atomic_without_range, f.block('t r', entities: [[2, 't'], [3, 'r']])], map)
    expect(html).to include('[protocols.io note not imported]', '[protocols.io legend not imported]', '[protocols.io item not imported]',
                            '[protocols.io temperature not imported]', '>Secret</span>')
    expect(html).not_to include('example.org/r', 'placeholder')
    expect { renderer.render('{"entityMap": {}}') }.to raise_error(ProtocolImporters::ProtocolsIo::V3::NormalizerError)
  end

  it 'renders an emoji as its character or its escaped name (the text under it is a placeholder), without a name as a marker' do
    map = { 0 => f.entity('emoji', 'guid' => 'E1', 'name' => ':tm:'), 1 => f.entity('emoji', 'name' => ':<b>x:'),
            2 => f.entity('emoji', 'guid' => 'E3') }
    html = render([f.block("Reagent \u2031 one, q two, z three", entities: [[0, "\u2031"], [1, 'q'], [2, 'z']])], map)
    expect(html).to include("Reagent \u2122 one, :&lt;b&gt;x: two, ", '[protocols.io emoji not imported]')
    expect(html).not_to include("\u2031", '<b>')
  end

  it 'renders references to other steps with their protocols.io number, and markers for anything unusable' do
    map = { 0 => f.entity('gotostep', 'step_guid' => 'G1', 'title' => 'Repeat'), 1 => f.entity('gotostep', 'step_guid' => 'nope'),
            2 => f.entity('notes', 'not a doc'), 3 => { 'type' => 'image' } }
    html = render([f.block('go bad', entities: [[0, 'go'], [1, 'bad']]), f.atomic(2), f.atomic(3)], map)
    expect(html).to include('Go to step 4.2: Repeat', '[protocols.io gotostep not imported]', '[protocols.io image not imported]')
  end
end

describe OpenbenchTaskLayout::ProtocolsIo, type: :model do
  let(:payload) { ObtPioFixture.payload }

  it 'applies one URL policy to links' do
    {
      '/files/x.pdf' => 'https://www.protocols.io/files/x.pdf', 'https://example.org/a?b=1#c' => 'https://example.org/a?b=1#c',
      'https:notes.html' => nil, 'http:/x' => nil, '//evil.example/x' => nil, 'javascript:alert(1)' => nil, 'notes.html' => nil,
      '#top' => nil, 'https://u:p@example.org/' => nil, 'https://content.protocols.io/files/a.pdf?sig=1' => nil,
      'https://files.protocols.io/a#x' => nil, 'https://CONTENT.protocols.io./files/a?x' => nil, 'https://content%2Eprotocols.io/a' => nil,
      'https://content.protocols.io/files/a.pdf' => 'https://content.protocols.io/files/a.pdf', 'https://exa mple.org' => nil
    }.each { |url, want| expect(described_class.safe_href(url)).to eq(want), url }
    expect(described_class.text_safe('see https://files.protocols.io/x.png?X-Amz-Credential=abc now')).to eq 'see [protocols.io file] now'
    expect(described_class.text_safe('a https://content.protocols.io?sig=1 b')).to eq 'a [protocols.io file] b'
    expect(described_class.sanitize_import('<span title="https://files.protocols.io/a?sig=2">x</span>')).not_to include('sig=2')
    # a line break ends the run (the next line's words stay); the rewrite is linear in multibyte text with many URLs
    expect(described_class.sanitize_import('<p>é https://files.protocols.io/a?sig=1<br>Keep this</p>'))
      .to eq '<p>é [protocols.io file]<br>Keep this</p>'
    many = "<p>#{Array.new(4_000) { 'ééé https://files.protocols.io/x?<b>s</b>=1 ' }.join}</p>"
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    out = described_class.sanitize_import(many)
    expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 5
    expect(out.scan('[protocols.io file]').size).to eq 4_000
    expect(out).not_to include('=1')
  end

  it 'keeps fixed styles only, in both passes (generated HTML and a re-posted copy give the same result)' do
    once = described_class.sanitize_import(ObtPioFixture.paragraphs('x').then { |d| OpenbenchTaskLayout::ProtocolsIo::Draft::Renderer.new.render(d) } +
                                           %(<span style="#{OpenbenchTaskLayout::ProtocolsIo::Draft::REAGENT}">r</span><td style="text-align: center">c</td>))
    expect(described_class.sanitize_import(once)).to eq once
    expect(once).to include('background-color')
    expect(described_class.sanitize_import('<span style="color: red">r</span><p style="text-align: center; color: red">p</p>'))
      .to eq '<span>r</span><p>p</p>'
  end

  it 'keeps upstream content inside its own block in the preview (a heading in a step cannot add a top-level one)' do
    payload['description'] = ObtPioFixture.json([ObtPioFixture.block('Steps', type: 'header-two'), ObtPioFixture.block('fake')])
    steps = described_class.ordered_steps(payload)
    html = described_class.render_preview(payload, steps, described_class.normalize(payload, 'x'))
    top = Nokogiri::HTML5.fragment(html).children.select { |n| n.name == 'h2' }.map(&:text)
    expect(top).to eq ['Steps']
  end

  it 'keeps an image-only section (import keeps the protocols.io image, the preview shows its label)' do
    payload['before_start'] = ObtPioFixture.json([ObtPioFixture.atomic(0)],
                                                 0 => ObtPioFixture.entity('image', 'source' => 'https://files.protocols.io/files/diagram.png',
                                                                                    'original_name' => 'Setup diagram'))
    normalized = described_class.normalize(payload, 'x')
    expect(normalized[:protocol][:description][:obt_html]).to include('<h3>Before start</h3><figure><img src="https://files.protocols.io/files/diagram.png"')
    html = described_class.render_preview(payload, described_class.ordered_steps(payload), normalized)
    expect(html).to include('Before start', '[Setup diagram]')
    expect(html).not_to include('<img')
  end

  it 'keeps core templates for anything without rendered HTML (core v3 path)' do
    expect(ProtocolImporters::StepDescriptionBuilder.generate({ description: { body: '<p>v3 body</p>', components: [] } }.with_indifferent_access))
      .to include('v3 body')
    expect(ProtocolImporters::StepDescriptionBuilder.generate({ description: { obt_html: '<p>v4</p>', body: '' } }.with_indifferent_access))
      .to eq '<p>v4</p>'
  end

  describe 'the detail read (a local HTTP server, real HTTParty)' do
    # WebMock off entirely: its Net::HTTP adapter reads a real answer to the end before yielding chunks
    around do |example|
      WebMock.disable!
      example.run
    ensure
      WebMock.enable!
      WebMock.disable_net_connect!
    end

    # serves one chunked answer per connection: the block writes the body chunks
    def serve(&block)
      server = TCPServer.new('127.0.0.1', 0)
      thread = Thread.new do
        socket = server.accept
        socket.readpartial(4096)
        socket.write("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n")
        sent = block.call(->(bytes) { socket.write("#{bytes.bytesize.to_s(16)}\r\n#{bytes}\r\n") })
        socket.write("0\r\n\r\n")
        sent
      rescue Errno::EPIPE, Errno::ECONNRESET, IOError
        :aborted
      ensure
        socket&.close
      end
      ["http://127.0.0.1:#{server.addr[1]}/x", thread, server]
    end

    # an HTTParty client like the API client, without its base_uri (HTTParty refuses another host than the base_uri's)
    let(:client) do
      Class.new do
        include HTTParty
        default_timeout 5
        follow_redirects false

        def with_handle_network_errors
          yield
        end
      end.new
    end

    it 'aborts a body over the cap before the end of the stream' do
      written = 0
      url, thread, server = serve do |chunk|
        2000.times do
          chunk.call('x' * 65_536)
          written += 65_536
        end
      end
      expect { described_class.capped_get(client, url, {}) }.to raise_error(ProtocolImporters::ProtocolsIo::V3::Error) { |e|
        expect(e.error_type).to eq :too_large
      }
      thread.join(5)
      expect(written).to be < 2000 * 65_536
      server.close
    end

    it 'joins a multi-byte character split across chunks' do
      body = { 'payload' => { 'title' => 'µ°é' }, 'status_code' => 0 }.to_json.b
      cut = body.index("\xC2".b) + 1
      url, thread, server = serve do |chunk|
        chunk.call(body[0, cut])
        chunk.call(body[cut..])
      end
      detail = described_class.capped_get(client, url, {})
      expect(described_class.parse_json(detail.body).dig('payload', 'title')).to eq 'µ°é'
      thread.join(5)
      server.close
    end

    it 'stops a trickling answer at the overall deadline' do
      stub_const('OpenbenchTaskLayout::ProtocolsIo::DETAIL_DEADLINE', 1)
      url, thread, server = serve do |chunk|
        20.times do
          chunk.call(' ')
          sleep 0.2
        end
      end
      expect { described_class.capped_get(client, url, {}) }.to raise_error(ProtocolImporters::ProtocolsIo::V3::Error) { |e|
        expect(e.error_type).to eq :timeout
      }
      thread.join(6)
      server.close
    end
  end
end

describe 'real protocols.io fixtures (not in the repository)', type: :model do
  # The real answers (and the checks that quote them) are third-party content: they stay outside the repository.
  dir = ENV['OBT_PIO_REAL_FIXTURES'].presence || Rails.root.join('.trial/plans/protocols-io-formatting/fixtures').to_s
  ids = %w(117877 223457 441 92033)
  checks = File.join(dir, 'checks.rb')
  available = ids.all? { |id| File.file?(File.join(dir, "#{id}.json")) } && File.file?(checks)

  before do
    skip "real protocols.io fixtures not present (set OBT_PIO_REAL_FIXTURES to a directory with #{ids.join(', ')} .json and checks.rb)" unless available
  end

  def normalized(id, dir)
    PIO.normalize(JSON.parse(File.read(File.join(dir, "#{id}.json")))['payload'], 'x')[:protocol]
  end

  def all_html(protocol)
    ([protocol[:description][:obt_html]] + protocol[:steps].map { |s| s[:description][:obt_html] }).join
  end

  it 'renders the real protocols as the checks kept with them expect (tables, chips, boxes, code, images, lists, numbering)' do
    instance_eval(File.read(checks), checks) # rubocop:disable Security/Eval -- local, owner-provided check file
  end
end

describe ProtocolsController, type: :controller do
  include_context 'obt protocols.io'
  login_user
  render_views

  it 'closes the protocols.io modal without the token, and renders the sandboxed preview iframe with it' do
    team = create :team, created_by: subject.current_user
    without_token
    get :protocolsio_index, params: { team: team.id }, format: :json
    expect(response).to have_http_status(:forbidden)
    ENV['PROTOCOLS_IO_ACCESS_TOKEN'] = 'obt-dummy-bearer'
    get :protocolsio_index, params: { team: team.id }, format: :json
    expect(response).to have_http_status(:success)
    iframe = Nokogiri::HTML(JSON.parse(response.body)['html']).at_css('iframe.preview-iframe')
    expect(iframe['sandbox']).to eq 'allow-same-origin'
  end
end

describe 'script/check_protocols_io.rb', type: :model do
  include_context 'obt protocols.io'

  let(:script) { OpenbenchTaskLayout::Engine.root.join('script/check_protocols_io.rb').to_s }
  let(:list) { file_fixture('protocol_importers/protocols_io/v3/protocols.json').read }
  let(:title) { 'Producing rooted cassava plantlets for use in pot experiments' }

  def run_check
    out = StringIO.new
    status = nil
    $stdout = out
    begin
      load script
    rescue SystemExit => e
      status = e.status
    ensure
      $stdout = STDOUT
    end
    [status, out.string]
  end

  def stub_detail(&block)
    stub_v4(22_532) do |d|
      d['payload']['title'] = title
      block&.call(d)
    end
  end

  def answer
    ObtPioFixture.answer(22_532).tap { |d| d['payload']['title'] = title }
  end

  def stub_two(first, second)
    stub_request(:get, v4_url(22_532)).to_return({ status: 200, body: first.to_json, headers: json_headers },
                                                 { status: 200, body: second.to_json, headers: json_headers })
  end

  def list_item(blocks_text)
    ObtPioFixture.json(blocks_text.map { |t| ObtPioFixture.block(t, type: 'ordered-list-item') })
  end

  before do
    create :team, created_by: create(:user)
    stub_request(:get, %r{\Ahttps://www\.protocols\.io/api/v3/+publications}).to_return(status: 200, body: list, headers: json_headers)
    stub_request(:get, %r{\Ahttps://www\.protocols\.io/api/v3/+protocols\?}).to_return(status: 200, body: list, headers: json_headers)
  end

  it 'passes with working answers (4 API requests with the bearer, nothing saved, no image downloaded)' do
    detail = stub_detail
    status, out = nil
    expect { status, out = run_check }.not_to change(Protocol, :count)
    expect(status).to be_nil.or eq(0)
    expect(out.lines.last).to eq "PROTOCOLS_IO_OK\n"
    expect(detail).to have_been_requested.twice
    expect(a_request(:get, %r{/api/v3/+publications}).with(headers: { 'Authorization' => 'Bearer obt-dummy-bearer' })).to have_been_made.once
    expect(a_request(:get, %r{/api/v3/+protocols\?.*key=PCR}).with(headers: { 'Authorization' => 'Bearer obt-dummy-bearer' }))
      .to have_been_made.once
    expect(a_request(:get, v4_url(22_532)).with(headers: { 'Authorization' => 'Bearer obt-dummy-bearer' })).to have_been_made.twice
    expect(requests_made).to eq 4
    expect(out).not_to include('obt-dummy-bearer')
  end

  it 'fails with a stable label on a malformed search hit, without further requests' do
    bad = JSON.parse(list)
    bad['items'][0]['id'] = '../x'
    stub_request(:get, %r{\Ahttps://www\.protocols\.io/api/v3/+protocols\?}).to_return(status: 200, body: bad.to_json, headers: json_headers)
    status, out = run_check
    expect(status).to eq 1
    expect(out.lines.last).to eq "PROTOCOLS_IO_FAILED search \"PCR\": first hit has no valid id\n"
    expect(requests_made).to eq 2
  end

  it 'fails with a stable label without a team' do
    allow(Team).to receive(:order).and_return(Team.none)
    status, out = run_check
    expect(status).to eq 1
    expect(out.lines.last).to eq "PROTOCOLS_IO_FAILED setup: no user or team in this database\n"
  end

  it 'fails with a stable label when the detail call is refused' do
    stub_request(:get, v4_url(22_532)).to_return(status: 400, body: { status_code: 1218, status_text: 'x' }.to_json,
                                                 headers: json_headers)
    status, out = run_check
    expect(status).to eq 1
    expect(out.lines.last).to eq "PROTOCOLS_IO_FAILED protocol 22532: invalid_token\n"
  end

  it 'fails with a stable label on a protocol with step cases' do
    stub_detail { |d| d['payload']['steps'][1]['cases'] = [{ 'title' => 'case 1' }] }
    status, out = run_check
    expect(status).to eq 1
    expect(out.lines.last).to eq "PROTOCOLS_IO_FAILED protocol 22532: unsupported_branches\n"
  end

  it 'fails when the steps have no text to compare' do
    stub_detail { |d| d['payload']['steps'].each { |s| s['step'] = draft('x') } }
    status, out = run_check
    expect(status).to eq 1
    expect(out.lines.last).to eq "PROTOCOLS_IO_FAILED protocol 22532: no step text\n"
  end

  it 'fails when the steps are empty, even if the description repeats a step phrase' do
    stub_detail do |d|
      d['payload']['description'] = draft('Thaw the synthetic buffer QX on ice before use.')
      d['payload']['steps'].each { |s| s['step'] = '' }
    end
    status, out = run_check
    expect(status).to eq 1
    expect(out.lines.last).to start_with('PROTOCOLS_IO_FAILED ')
    expect(out).not_to include('PROTOCOLS_IO_OK')
  end

  it 'fails when only the second answer has empty steps (a description in step markup does not count)' do
    bad = answer.tap do |d|
      d['payload']['description'] = ObtPioFixture.json([ObtPioFixture.block('Steps', type: 'header-two'),
                                                        ObtPioFixture.block('Thaw the synthetic buffer QX on ice')])
      d['payload']['steps'].each { |st| st['step'] = '' }
    end
    stub_two(answer, bad)
    status, out = run_check
    expect(status).to eq 1
    expect(out.lines.last).to start_with('PROTOCOLS_IO_FAILED preview 22532: ')
  end

  it 'fails when only the FIRST answer (the build) has empty steps' do
    bad = answer.tap { |d| d['payload']['steps'].each { |st| st['step'] = '' } }
    stub_two(bad, answer)
    status, out = run_check
    expect(status).to eq 1
    expect(out.lines.last).to eq "PROTOCOLS_IO_FAILED protocol 22532: no step text\n"
  end

  it 'fails when the second answer has different instructions (same id, title and step count)' do
    other = answer.tap { |d| d['payload']['steps'][0]['step'] = draft('Something else entirely here.') }
    stub_two(answer, other)
    status, out = run_check
    expect(status).to eq 1
    expect(out.lines.last).to eq "PROTOCOLS_IO_FAILED preview 22532: preview and build differ\n"
  end

  it 'does not take a step heading (section) as evidence of a rendered step body' do
    allow(PIO).to receive(:render_preview).and_wrap_original do |m, *args|
      m.call(*args).gsub(%r{<div><p>[^<]*</p>.*?</div>}m, '<div></div>')
    end
    stub_detail do |d|
      d['payload']['stats'] = { 'number_of_steps' => 1 }
      d['payload']['steps'] = [d['payload']['steps'][1].merge('section' => 'Thaw the synthetic buffer', 'step' => draft('Thaw the synthetic buffer.'))]
    end
    status, out = run_check
    expect(status).to eq 1
    expect(out.lines.last).to start_with('PROTOCOLS_IO_FAILED preview 22532: preview has no step text')
  end

  it 'fails when the second answer differs only in a table value, or has an empty title' do
    table = answer.tap { |d| d['payload']['steps'][0]['step'] = d['payload']['steps'][0]['step'].gsub('5 µL', '50 µL') }
    untitled = answer.tap { |d| d['payload'].merge!('title' => '', 'description' => draft(title)) }
    [table, untitled].each do |second|
      WebMock.reset!
      stub_request(:get, %r{\Ahttps://www\.protocols\.io/api/v3/+publications}).to_return(status: 200, body: list, headers: json_headers)
      stub_request(:get, %r{\Ahttps://www\.protocols\.io/api/v3/+protocols\?}).to_return(status: 200, body: list, headers: json_headers)
      stub_two(answer, second)
      status, out = run_check
      expect(status).to eq 1
      expect(out.lines.last).to start_with('PROTOCOLS_IO_FAILED preview 22532: ')
    end
  end

  it 'passes a protocol whose only step is a list of one-word instructions' do
    stub_detail do |d|
      d['payload']['stats'] = { 'number_of_steps' => 1 }
      d['payload']['steps'] = [d['payload']['steps'][1].merge('step' => list_item(%w(Mix Spin)))]
    end
    status, out = run_check
    expect(out.lines.last).to eq "PROTOCOLS_IO_OK\n"
    expect(status).to be_nil.or eq(0)
  end

  it 'fails on a truncated answer (fewer steps than protocols.io reports) and on an empty step' do
    stub_detail do |d|
      d['payload']['steps'].reject! { |st| st['guid'].start_with?('C') }
      d['payload']['stats'] = { 'number_of_steps' => 3 }
    end
    status, out = run_check
    expect(status).to eq 1
    expect(out.lines.last).to eq "PROTOCOLS_IO_FAILED preview 22532: 2 step(s), protocols.io reports 3\n"
    stub_detail { |d| d['payload']['steps'].find { |st| st['guid'].start_with?('B') }['step'] = draft('') }
    status, out = run_check
    expect(status).to eq 1
    expect(out.lines.last).to eq "PROTOCOLS_IO_FAILED protocol 22532: a step is empty\n"
  end

  it 'fails when the preview renders only some step bodies' do
    allow(PIO).to receive(:render_preview).and_wrap_original do |m, *args|
      m.call(*args).sub('Centrifuge the synthetic lysate briefly', '')
    end
    stub_detail
    status, out = run_check
    expect(status).to eq 1
    expect(out.lines.last).to eq "PROTOCOLS_IO_FAILED preview 22532: preview has no step text for step 2\n"
  end

  it 'passes when a step body contains its own "Steps" heading' do
    stub_detail do |d|
      d['payload']['steps'][0]['step'] = ObtPioFixture.json([ObtPioFixture.block('Record the synthetic dilution gently.'),
                                                             ObtPioFixture.block('Steps', type: 'header-two')])
    end
    status, out = run_check
    expect(out.lines.last).to eq "PROTOCOLS_IO_OK\n"
    expect(status).to be_nil.or eq(0)
  end

  it 'passes a protocol whose only step text is a numbered list' do
    stub_detail do |d|
      d['payload']['stats'] = { 'number_of_steps' => 1 }
      d['payload']['steps'] = [d['payload']['steps'][1].merge('step' => list_item(['Mix buffer gently']))]
    end
    status, out = run_check
    expect(out.lines.last).to eq "PROTOCOLS_IO_OK\n"
    expect(status).to be_nil.or eq(0)
  end

  it 'fails when the second (preview) answer is refused' do
    stub_request(:get, v4_url(22_532)).to_return({ status: 200, body: answer.to_json, headers: json_headers }, { status: 429, body: 'slow down' })
    status, out = run_check
    expect(status).to eq 1
    expect(out.lines.last).to start_with('PROTOCOLS_IO_FAILED preview 22532: ')
  end

  it 'reports DISABLED with exit 3 without the token' do
    without_token
    status, out = run_check
    expect(status).to eq 3
    expect(out).to start_with('PROTOCOLS_IO_DISABLED')
  end
end
