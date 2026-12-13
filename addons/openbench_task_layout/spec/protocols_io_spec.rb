# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# protocols.io import on API v4 (lib/openbench_task_layout/protocols_io.rb, app/overrides/protocols/protocols_io.rb), at the
# controller boundary, offline: WebMock blocks every real connection, so a dummy token never leaves the test process.
# The v4 fixture (spec/fixtures/protocols_io_v4_protocol.json) is SYNTHETIC, shaped like the documented v4 example
# (apidoc.protocols.io, Get protocol, content_format=html); replace it with a sanitized real answer once one is recorded.
# Run (test DB; MAIL_FROM only satisfies the user factory's confirmation mail):
#   .trial/bin/app.sh env RAILS_ENV=test PROTOCOLS_IO_ACCESS_TOKEN=obt-dummy-bearer MAIL_FROM=noreply@example.invalid \
#     bundle exec rspec addons/openbench_task_layout/spec/protocols_io_spec.rb
require 'rails_helper'

PIO_API = %r{\Ahttps://www\.protocols\.io/api/v3/}
PIO_SENTINEL = 'obt-sentinel-7f3c'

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
  let(:v4_fixture) { JSON.parse(OpenbenchTaskLayout::Engine.root.join('spec/fixtures/protocols_io_v4_protocol.json').read) }

  def without_token
    ENV.delete('PROTOCOLS_IO_ACCESS_TOKEN')
  end

  def v4_url(id)
    "https://www.protocols.io/api/v4/protocols/#{id}?content_format=html"
  end

  # the v4 answer for <id>; the block may change the parsed fixture
  def stub_v4(id)
    data = v4_fixture
    data['payload']['id'] = id.to_i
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

describe ExternalProtocolsController, type: :controller do
  include_context 'obt protocols.io'
  login_user
  render_views

  let(:user) { subject.current_user }
  let(:team) { create :team, created_by: user }
  let(:other_team) { create :team, created_by: create(:user) }

  before { create(:viewer_role) unless UserRole.find_predefined_viewer_role }

  it 'has the add-on hooks installed, once, also after another install' do
    OpenbenchTaskLayout::ProtocolsIo.install!
    expect(OpenbenchTaskLayout::ProtocolsIo.installed?).to be true
    client = ProtocolImporters::ProtocolsIo::V3::ApiClient
    OpenbenchTaskLayout::ProtocolsIo.install!
    # core's originals stay core's (never captured from an earlier override)
    %i(single_protocol check_for_response_errors).each do |name|
      expect(OpenbenchTaskLayout::ProtocolsIo.core(client, name).source_location.first).to include('/app/utilities/protocol_importers/')
    end
    expect(described_class.ancestors.count(OpenbenchTaskLayout::ProtocolsIo::ControllerHook)).to eq 1
  end

  it "disables core's public-page fetch (no request)" do
    expect { ProtocolImporters::ProtocolsIo::V3::ApiClient.new.protocol_html_preview('x') }
      .to raise_error(ProtocolImporters::ProtocolsIo::V3::Error)
    expect(requests_made).to eq 0
  end

  describe 'POST create' do
    let(:steps) do
      [{ name: 'Synthetic step A', position: 0, description: '<p>Mix synthetic reagent Q.</p>',
         attachments: [{ name: 'a.pdf', url: 'https://files.protocols.io/a.pdf' },
                       { name: 'x', url: 'http://127.0.0.1:3100/x' }],
         tables_attributes: [{ contents: { data: [%w(a b), %w(1 2)] }.to_json }] },
       { name: 'Synthetic step B', position: 1, description: '<p>Spin.</p>',
         attachments: [{ name: 'y', url: 'http://169.254.169.254/latest/meta-data/' }] }].to_json
    end
    let(:params) do
      { team_id: team.id, source: 'other',
        protocol: { name: 'OBT synthetic import', authors: 'A. Fictional', published_on: Time.now.to_i,
                    protocol_type: 'in_repository_draft', description: '<p>Synthetic.</p>', steps: steps } }
    end

    it 'imports text, steps and tables, downloads no file, and records the protocols.io activity' do
      expect { post :create, params: params, format: :json }.to change(Protocol, :count).by(1)
      expect(response).to have_http_status(:success)
      protocol = Protocol.find(JSON.parse(response.body).dig('protocol', 'id'))
      expect(protocol.steps.count).to eq 2
      expect(protocol.steps.sum { |s| s.tables.count }).to eq 1
      expect(protocol.steps.sum { |s| s.assets.count }).to eq 0
      expect(Activity.where(type_of: :import_protocol_in_repository_from_protocols_io, subject: protocol)).to exist
      expect(requests_made).to eq 0
    end

    it 'grants the requested team-wide role on the imported template' do
      user.update!(current_team_id: team.id)
      role = UserRole.find_predefined_viewer_role
      post :create, params: params.deep_merge(protocol: { default_public_user_role_id: role.id }), format: :json
      expect(response).to have_http_status(:success)
      protocol = Protocol.find(JSON.parse(response.body).dig('protocol', 'id'))
      expect(protocol.team_assignments.where(team: team, user_role: role)).to exist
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
  end

  describe 'GET show (preview from v4 API data)' do
    def show(id, source: 'protocolsio/v3', team_id: team.id)
      get :show, params: { team_id: team_id, protocol_source: source, protocol_id: id }, format: :json
    end

    it 'renders the preview from one v4 request with the bearer; the HTML loads nothing' do
      api = stub_v4(424242)
      show('424242')
      expect(response).to have_http_status(:success)
      json = JSON.parse(response.body)
      expect(json['base_uri']).to eq 'https://www.protocols.io'
      expect(json['protocol_id']).to eq '424242'
      html = json['html']
      expect(html).to include('OBT synthetic plasmid check', 'Ada Fictional, Bo Placeholder', 'Thaw the synthetic buffer QX',
                              'Step 1: Preparation', 'Step 1.1: Preparation', 'Step 2', 'Centrifuge the synthetic lysate',
                              'Synthetic buffer QX — Fictional Supplies, cat. SQX-1', 'Wear gloves.', '[Gel image]',
                              '[Foreign figure]', '<ol start="3">', '<li>First instruction</li>', 'Buffer A')
      # steps in chain order, not in API array order
      expect(html.index('Thaw the synthetic')).to be < html.index('Centrifuge the synthetic')
      expect(html.index('Centrifuge the synthetic')).to be < html.index('Record the synthetic dilution')
      ['<img', 'src=', 'href=', '<a', '<script', '<style', 'onclick', 'alert(', 'Hidden reagent', '987654',
       '3. First'].each do |bad|
        expect(html).not_to include(bad)
      end
      expect(a_request(:get, v4_url(424242)).with(headers: { 'Authorization' => 'Bearer obt-dummy-bearer' })).to have_been_made.once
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

    it 'refuses malformed predecessor and cases fields, and what the import refuses (no usable date)' do
      stub_v4(27) { |d| d['payload']['steps'][1]['previous_guid'] = false } # the root (step A, listed second)
      stub_v4(271) { |d| d['payload']['steps'][1].delete('previous_guid') } # the root's predecessor omitted
      stub_v4(272) { |d| d['payload']['steps'][1]['step'] = { 'text' => 'Thaw the buffer on ice' } } # not HTML text
      stub_v4(273) { |d| d['payload']['steps'][1]['step'] = "#{'<div>' * 1000}deep#{'</div>' * 1000}" } # beyond parser limits
      draft = { blocks: [{ key: 'abc', text: 'Mix buffer gently', type: 'unstyled' }], entityMap: {} }.to_json
      stub_v4(275) { |d| d['payload']['steps'][1]['step'] = draft } # Draft.js JSON instead of HTML
      stub_v4(276) { |d| d['payload']['description'] = draft }
      stub_v4(277) { |d| d['payload']['materials_text'] = JSON.parse(draft) } # an object, not a string
      stub_v4(274) do |d|
        d['payload']['steps'][0]['step'] = "<table><tr><td colspan=\"200\">a</td></tr>#{'<tr><td>b</td></tr>' * 60}</table>"
      end
      stub_v4(28) { |d| d['payload']['steps'][0]['cases'] = { 'first_step_guid' => 'X' } }
      stub_v4(29) do |d|
        d['payload']['published_on'] = nil
        d['payload']['created_on'] = nil
      end
      stub_request(:get, v4_url(278)).to_return(status: 200, headers: json_headers,
                                                body: v4_fixture.tap { |d| d['payload']['id'] = 279 }.to_json) # another protocol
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
      allow(OpenbenchTaskLayout::ProtocolsIo).to receive(:clean_preview).and_raise(NoMethodError, 'cleaning defect')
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
    def build(id, team_id: team.id)
      get :new, params: { team_id: team_id, protocol_source: 'protocolsio/v3', protocol_client_id: id }
    end

    def form_value(html, name)
      Nokogiri::HTML(html).at_css("[name=\"#{name}\"]")&.[]('value')
    end

    it 'builds from one v4 request with the bearer, then imports exactly what the form carries (no request, no file)' do
      stub_v4(424242)
      build('424242')
      expect(response).to have_http_status(:success)
      html = JSON.parse(response.body)['html']
      expect(html).to include('obt-protocols-io-files-note')
      expect(a_request(:get, v4_url(424242)).with(headers: { 'Authorization' => 'Bearer obt-dummy-bearer' })).to have_been_made.once
      WebMock.reset_executed_requests!

      protocol_params = %w(name authors published_on protocol_type description steps).index_with do |f|
        form_value(html, "protocol[#{f}]")
      end
      expect(protocol_params['name']).to eq 'OBT synthetic plasmid check'
      expect(protocol_params['authors']).to eq 'Ada Fictional, Bo Placeholder'
      expect { post :create, params: { team_id: team.id, source: 'protocolsio/v3', protocol: protocol_params }, format: :json }
        .to change(Protocol, :count).by(1)
      expect(response).to have_http_status(:success)
      expect(requests_made).to eq 0

      protocol = Protocol.find(JSON.parse(response.body).dig('protocol', 'id'))
      steps = protocol.steps.order(:position)
      expect(steps.map(&:name)).to eq ['Step 1: Preparation', 'Step 1.1: Preparation', 'Step 2']
      expect(steps.sum { |s| s.assets.count }).to eq 0
      text = steps.map { |s| s.step_texts.first.text }
      expect(text[0]).to include('Thaw the synthetic buffer QX', '3. First instruction', '4. Second instruction',
                                 'href="https://www.protocols.io/files/obt-synthetic.pdf"', 'href="https://example.org/obt"',
                                 'src="https://files.protocols.io/obt-synthetic.png"', '[Foreign figure]', '<br>')
      expect(text[0]).not_to include('evil.example', 'notes.html', '#top', 'javascript:', 'onclick', '<script', '<ol', '<li')
      expect(text[1]).to include('• Keep cold')
      expect(text.join).not_to include('987654')
      table = JSON.parse(steps[2].tables.first.contents)['data']
      expect(table[0]).to eq %w(Dilution Volume)
      expect(table[1][0]).to eq '10^-3'
      expect(table[1][1].squish).to eq '5 µL then mix'
      expect(protocol.description).to include('A synthetic protocol used only in tests.', 'Second paragraph',
                                              'Buffer A | 10 mL', 'Buffer B | 2 mL', 'Wear gloves.',
                                              'Synthetic buffer QX — Fictional Supplies, cat. SQX-1', 'Synthetic warning text.')
      expect(protocol.description).not_to include('Hidden reagent', 'default_protocol.png', '<table')
      expect(Activity.where(type_of: :import_protocol_in_repository_from_protocols_io, subject: protocol)).to exist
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
        60 => [{ status: 301, headers: { 'Location' => 'https://evil.example/steal' } }, 'api_response_error']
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
      stub_v4(424242)
      logs = captured_logs { build('424242') }
      expect(logs).to include('/api/v4/protocols/424242')
      expect(logs).not_to include('obt-dummy-bearer')
    end

    it 'keeps a local failure (outside the protocols.io client) a server error, not an upstream 400' do
      stub_v4(424242)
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

describe OpenbenchTaskLayout::ProtocolsIo, type: :model do
  let(:payload) { JSON.parse(OpenbenchTaskLayout::Engine.root.join('spec/fixtures/protocols_io_v4_protocol.json').read)['payload'] }

  def saved_table(html)
    body = described_class.flatten_html(html, tables: :keep)
    JSON.parse(ProtocolImporters::TablesBuilder.extract_tables_from_html_string(body, true).first.contents)['data']
  end

  it 'keeps spanned cells under their columns (step tables and protocol-level tables)' do
    html = '<table><tr><th>Buffer</th><th>Sample</th><th>Volume</th></tr>' \
           '<tr><td rowspan="2">Buffer A</td><td>S1</td><td>5 µL</td></tr><tr><td>S2</td><td>10 µL</td></tr>' \
           '<tr><td colspan="2">Total</td><td>15 µL</td></tr></table>'
    expect(saved_table(html)).to eq [%w(Buffer Sample Volume), ['Buffer A', 'S1', '5 µL'], ['Buffer A', 'S2', '10 µL'],
                                     ['Total', 'Total', '15 µL']]
    text = described_class.flatten_html(html, tables: :text)
    expect(text).to include('Buffer A | S2 | 10 µL')
  end

  it 'keeps captions, exact large spans, and nested list items on their own lines' do
    html = '<table><caption>Use chilled buffer only</caption><tr><td colspan="51">wide</td><td>last</td></tr></table>'
    out = described_class.flatten_html(html, tables: :keep)
    expect(out).to include('Use chilled buffer only')
    data = saved_table(html)
    expect(data[0].size).to eq 52
    expect(data[0][51]).to eq 'last'
    expect(described_class.flatten_html(html, tables: :text)).to include('Use chilled buffer only')
    nested = described_class.flatten_html('<ol><li>Prepare<ol><li>Mix</li></ol></li></ol>', tables: :keep)
    expect(nested).to match(%r{1\. Prepare<br>\s*<ol><li>1\. Mix})
    reversed = described_class.flatten_html('<ol reversed><li>a</li><li>b</li><li>c</li></ol>', tables: :keep)
    expect(reversed).to include('3. a', '2. b', '1. c')
    expect(described_class.clean_preview('<ol reversed><li>a</li><li>b</li></ol>')).to include('<li value="2">a', '<li value="1">b')
  end

  it 'keeps link destinations in table cells as text' do
    expect(saved_table('<table><tr><td><a href="/files/setup.pdf">Setup instructions</a></td></tr></table>'))
      .to eq [['Setup instructions (https://www.protocols.io/files/setup.pdf)']]
  end

  it 'spans rowspan="0" to the end of its row group, and separates definition-list items' do
    expect(saved_table('<table><tr><td>pH &lt; 7 &amp; T &gt; 4 °C</td></tr></table>')).to eq [['pH < 7 & T > 4 °C']]
    html = '<table><tbody><tr><td rowspan="0">Buffer A</td><td>5 mL</td></tr><tr><td>10 mL</td></tr></tbody></table>'
    expect(saved_table(html)).to eq [['Buffer A', '5 mL'], ['Buffer A', '10 mL']]
    big = "<table><tbody><tr><td rowspan=\"0\" colspan=\"10\">Buffer A</td></tr>#{'<tr></tr>' * 1000}</tbody></table>"
    expect { described_class.flatten_html(big, tables: :keep) }.to raise_error(ProtocolImporters::ProtocolsIo::V3::NormalizerError)
    dl = described_class.flatten_html('<dl><dt>Buffer A</dt><dd>5 mL</dd><dt>Buffer B</dt><dd>2 mL</dd></dl>', tables: :keep)
    expect(ActionController::Base.helpers.sanitize(dl, tags: %w(a img i br))).to match(/Buffer A<br>\s*5 mL<br>\s*Buffer B/)
  end

  it 'keeps upstream HTML inside its own block in the preview (a stray closing tag cannot break out)' do
    payload['description'] = '<p>Abstract</p></div><h2>Steps</h2><p>fake</p>'
    html = described_class.render_preview(payload, described_class.ordered_steps(payload))
    top = Nokogiri::HTML5.fragment(html).children.select { |n| n.name == 'h2' }.map(&:text)
    expect(top).to eq ['Steps']
  end

  it 'keeps the lines of preformatted text on import' do
    out = described_class.flatten_html("<pre>Initial denaturation: 95 °C for 2 min\nAnnealing: 58 °C for 30 s</pre>", tables: :keep)
    expect(ActionController::Base.helpers.sanitize(out, tags: %w(a img i br)))
      .to match(/95 °C for 2 min<br>Annealing: 58 °C/)
    code = described_class.flatten_html("<pre>if ready:\n    run()</pre>", tables: :keep)
    expect(code).to include('if ready:<br>&nbsp;&nbsp;&nbsp;&nbsp;run()')
  end

  it 'keeps ordered-list numbering (negative start, explicit li values) on import and in the preview' do
    html = '<ol start="-2"><li>First</li><li value="5">Second</li><li>Third</li></ol>'
    expect(described_class.flatten_html(html, tables: :keep)).to include('-2. First', '5. Second', '6. Third')
    expect(described_class.clean_preview(html)).to include('<ol start="-2">', '<li value="5">')
  end

  it 'drops hrefs that would resolve against SciNote' do
    html = '<a href="https:notes.html">a</a><a href="http:/x">b</a><a href="//evil.example/x">c</a><a href="https://example.org/y">d</a>'
    out = described_class.flatten_html(html, tables: :keep)
    expect(out.scan('href=').size).to eq 1
    expect(out).to include('href="https://example.org/y"')
  end

  it 'keeps an image-only section (import keeps the protocols.io image, the preview shows its label)' do
    payload['before_start'] = '<img src="https://files.protocols.io/diagram.png" alt="Setup diagram">'
    extra = described_class.normalize(payload, 'x')[:protocol][:description][:extra_content]
    expect(extra.find { |e| e[:title] == 'Before start' }[:body]).to include('src="https://files.protocols.io/diagram.png"')
    html = described_class.render_preview(payload, described_class.ordered_steps(payload))
    expect(html).to include('Before start', '[Setup diagram]')
    expect(html).not_to include('<img')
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
    stub_v4(22532) do |d|
      d['payload']['title'] = title
      block&.call(d)
    end
  end

  before do
    create :team, created_by: create(:user)
    stub_request(:get, %r{\Ahttps://www\.protocols\.io/api/v3/+publications}).to_return(status: 200, body: list, headers: json_headers)
    stub_request(:get, %r{\Ahttps://www\.protocols\.io/api/v3/+protocols\?}).to_return(status: 200, body: list, headers: json_headers)
  end

  it 'passes with working answers (4 API requests with the bearer, nothing saved)' do
    detail = stub_detail
    status, out = nil
    expect { status, out = run_check }.not_to change(Protocol, :count)
    expect(status).to be_nil.or eq(0)
    expect(out.lines.last).to eq "PROTOCOLS_IO_OK\n"
    expect(detail).to have_been_requested.twice
    expect(a_request(:get, %r{/api/v3/+publications}).with(headers: { 'Authorization' => 'Bearer obt-dummy-bearer' })).to have_been_made.once
    expect(a_request(:get, %r{/api/v3/+protocols\?.*key=PCR}).with(headers: { 'Authorization' => 'Bearer obt-dummy-bearer' }))
      .to have_been_made.once
    expect(a_request(:get, v4_url(22532)).with(headers: { 'Authorization' => 'Bearer obt-dummy-bearer' })).to have_been_made.twice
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
    stub_request(:get, v4_url(22532)).to_return(status: 400, body: { status_code: 1218, status_text: 'x' }.to_json,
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
    stub_detail { |d| d['payload']['steps'].each { |s| s['step'] = '<p>x</p>' } }
    status, out = run_check
    expect(status).to eq 1
    expect(out.lines.last).to eq "PROTOCOLS_IO_FAILED protocol 22532: no step text\n"
  end

  it 'fails when the steps are empty, even if the description repeats a step phrase' do
    stub_detail do |d|
      d['payload']['description'] = '<p>Thaw the synthetic buffer QX on ice before use.</p>'
      d['payload']['steps'].each { |s| s['step'] = '' }
    end
    status, out = run_check
    expect(status).to eq 1
    expect(out.lines.last).to start_with('PROTOCOLS_IO_FAILED ')
    expect(out).not_to include('PROTOCOLS_IO_OK')
  end

  it 'fails when only the second answer has empty steps (a description in step markup does not count)' do
    good = JSON.parse(v4_fixture.to_json).tap { |d| d['payload'].merge!('title' => title, 'id' => 22532) }
    bad = JSON.parse(v4_fixture.to_json).tap do |d|
      d['payload'].merge!('title' => title, 'id' => 22532)
      d['payload']['description'] = '<h2>Steps</h2><p class="obt-step">Thaw the synthetic buffer QX on ice</p>'
      d['payload']['steps'].each { |st| st['step'] = '' }
    end
    stub_request(:get, v4_url(22532)).to_return({ status: 200, body: good.to_json, headers: json_headers },
                                                { status: 200, body: bad.to_json, headers: json_headers })
    status, out = run_check
    expect(status).to eq 1
    expect(out.lines.last).to start_with('PROTOCOLS_IO_FAILED preview 22532: ')
  end

  it 'fails when only the FIRST answer (the build) has empty steps' do
    good = JSON.parse(v4_fixture.to_json).tap { |d| d['payload'].merge!('title' => title, 'id' => 22532) }
    bad = JSON.parse(v4_fixture.to_json).tap do |d|
      d['payload'].merge!('title' => title, 'id' => 22532)
      d['payload']['steps'].each { |st| st['step'] = '' }
    end
    stub_request(:get, v4_url(22532)).to_return({ status: 200, body: bad.to_json, headers: json_headers },
                                                { status: 200, body: good.to_json, headers: json_headers })
    status, out = run_check
    expect(status).to eq 1
    expect(out.lines.last).to eq "PROTOCOLS_IO_FAILED protocol 22532: no step text\n"
  end

  it 'fails when the second answer has different instructions (same id, title and step count)' do
    good = JSON.parse(v4_fixture.to_json).tap { |d| d['payload'].merge!('title' => title, 'id' => 22532) }
    other = JSON.parse(good.to_json).tap { |d| d['payload']['steps'][0]['step'] = '<p>Something else entirely here.</p>' }
    stub_request(:get, v4_url(22532)).to_return({ status: 200, body: good.to_json, headers: json_headers },
                                                { status: 200, body: other.to_json, headers: json_headers })
    status, out = run_check
    expect(status).to eq 1
    expect(out.lines.last).to eq "PROTOCOLS_IO_FAILED preview 22532: preview and build differ\n"
  end

  it 'does not take a step heading (section) as evidence of a rendered step body' do
    allow(OpenbenchTaskLayout::ProtocolsIo).to receive(:render_preview).and_wrap_original do |m, payload, steps|
      m.call(payload, steps).gsub(%r{<div><p>[^<]*</p>.*?</div>}m, '<div></div>')
    end
    stub_detail do |d|
      d['payload']['stats'] = { 'number_of_steps' => 1 }
      d['payload']['steps'] = [d['payload']['steps'][1].merge('section' => 'Thaw the synthetic buffer', 'step' => '<p>Thaw the synthetic buffer.</p>')]
    end
    status, out = run_check
    expect(status).to eq 1
    expect(out.lines.last).to start_with('PROTOCOLS_IO_FAILED preview 22532: preview has no step text')
  end

  it 'fails when the second answer differs only in a table value, or has an empty title' do
    good = JSON.parse(v4_fixture.to_json).tap { |d| d['payload'].merge!('title' => title, 'id' => 22532) }
    table = JSON.parse(good.to_json).tap { |d| d['payload']['steps'][0]['step'] = d['payload']['steps'][0]['step'].sub('5 µL', '50 µL') }
    untitled = JSON.parse(good.to_json).tap { |d| d['payload'].merge!('title' => '', 'description' => "<p>#{title}</p>") }
    [table, untitled].each do |second|
      WebMock.reset!
      stub_request(:get, %r{\Ahttps://www\.protocols\.io/api/v3/+publications}).to_return(status: 200, body: list, headers: json_headers)
      stub_request(:get, %r{\Ahttps://www\.protocols\.io/api/v3/+protocols\?}).to_return(status: 200, body: list, headers: json_headers)
      stub_request(:get, v4_url(22532)).to_return({ status: 200, body: good.to_json, headers: json_headers },
                                                  { status: 200, body: second.to_json, headers: json_headers })
      status, out = run_check
      expect(status).to eq 1
      expect(out.lines.last).to start_with('PROTOCOLS_IO_FAILED preview 22532: ')
    end
  end

  it 'passes a protocol whose only step is a list of one-word instructions' do
    stub_detail do |d|
      d['payload']['stats'] = { 'number_of_steps' => 1 }
      d['payload']['steps'] = [d['payload']['steps'][1].merge('step' => '<ol><li>Mix</li><li>Spin</li></ol>')]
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
    stub_detail { |d| d['payload']['steps'].find { |st| st['guid'].start_with?('B') }['step'] = '<p><br></p>' }
    status, out = run_check
    expect(status).to eq 1
    expect(out.lines.last).to eq "PROTOCOLS_IO_FAILED protocol 22532: a step is empty\n"
  end

  it 'fails when the preview renders only some step bodies' do
    allow(OpenbenchTaskLayout::ProtocolsIo).to receive(:render_preview).and_wrap_original do |m, payload, steps|
      m.call(payload, steps).sub('Centrifuge the synthetic lysate briefly.', '')
    end
    stub_detail
    status, out = run_check
    expect(status).to eq 1
    expect(out.lines.last).to eq "PROTOCOLS_IO_FAILED preview 22532: preview has no step text for step 2\n"
  end

  it 'passes when a step body contains its own "Steps" heading' do
    stub_detail { |d| d['payload']['steps'][0]['step'] = '<p>Record the synthetic dilution gently.</p><h2>Steps</h2>' }
    status, out = run_check
    expect(out.lines.last).to eq "PROTOCOLS_IO_OK\n"
    expect(status).to be_nil.or eq(0)
  end

  it 'passes a protocol whose only step text is a numbered list' do
    stub_detail do |d|
      d['payload']['stats'] = { 'number_of_steps' => 1 }
      d['payload']['steps'] = [d['payload']['steps'][1].merge('step' => '<ol><li>Mix buffer gently</li></ol>')]
    end
    status, out = run_check
    expect(out.lines.last).to eq "PROTOCOLS_IO_OK\n"
    expect(status).to be_nil.or eq(0)
  end

  it 'fails when the second (preview) answer is refused' do
    body = v4_fixture.tap { |d| d['payload'].merge!('title' => title, 'id' => 22532) }.to_json
    stub_request(:get, v4_url(22532)).to_return({ status: 200, body: body, headers: json_headers }, { status: 429, body: 'slow down' })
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
