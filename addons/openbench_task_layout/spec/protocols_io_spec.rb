# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# protocols.io hardening (lib/openbench_task_layout/protocols_io.rb, app/overrides/protocols/protocols_io.rb), at the controller
# boundary, offline: WebMock blocks every real connection, so a dummy token never leaves the test process.
# Run (test DB; MAIL_FROM only satisfies the user factory's confirmation mail):
#   .trial/bin/app.sh env RAILS_ENV=test PROTOCOLS_IO_ACCESS_TOKEN=obt-dummy-bearer MAIL_FROM=noreply@example.invalid \
#     bundle exec rspec addons/openbench_task_layout/spec/protocols_io_spec.rb
require 'rails_helper'

PIO_API = %r{\Ahttps://www\.protocols\.io/api/v3/}
PIO_VIEW = %r{\Ahttps://www\.protocols\.io/view/}

RSpec.shared_context 'obt protocols.io' do
  around do |example|
    WebMock.disable_net_connect!
    saved = ENV.fetch('PROTOCOLS_IO_ACCESS_TOKEN', nil)
    raise 'run with PROTOCOLS_IO_ACCESS_TOKEN=obt-dummy-bearer' if saved.blank?

    example.run
  ensure
    ENV['PROTOCOLS_IO_ACCESS_TOKEN'] = saved
  end

  def without_token
    ENV.delete('PROTOCOLS_IO_ACCESS_TOKEN')
  end
end

describe ExternalProtocolsController, type: :controller do
  include_context 'obt protocols.io'
  login_user
  render_views

  let(:user) { subject.current_user }
  let(:team) { create :team, created_by: user }

  it 'has the add-on hooks installed' do
    expect(OpenbenchTaskLayout::ProtocolsIo.installed?).to be true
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
      expect(WebMock::RequestRegistry.instance.requested_signatures.hash).to be_empty
    end

    it 'grants the requested team-wide role on the imported template' do
      user.update!(current_team_id: team.id)
      role = UserRole.find_predefined_viewer_role || create(:viewer_role)
      grant = params.deep_merge(protocol: { default_public_user_role_id: role.id })
      post :create, params: grant, format: :json
      expect(response).to have_http_status(:success)
      protocol = Protocol.find(JSON.parse(response.body).dig('protocol', 'id'))
      expect(protocol.team_assignments.where(team: team, user_role: role)).to exist
    end

    it 'refuses a user without permission on the team (403, nothing saved, no request)' do
      other_team = create :team, created_by: create(:user)
      expect { post :create, params: params.merge(team_id: other_team.id), format: :json }.not_to change(Protocol, :count)
      expect(response).to have_http_status(:forbidden)
      expect(WebMock::RequestRegistry.instance.requested_signatures.hash).to be_empty
    end

    it 'is closed without the token' do
      without_token
      expect { post :create, params: params, format: :json }.not_to change(Protocol, :count)
      expect(response).to have_http_status(:forbidden)
    end
  end

  describe 'GET show (preview)' do
    let(:page) do
      <<~HTML
        <!DOCTYPE html><html><head><title>t</title><style>p{color:red}</style><link rel="stylesheet" href="/x.css">
        <script src="/obt-probe.js"></script></head><body>
        <h1>Synthetic protocol</h1><p onclick="alert(1)">Step one text</p>
        <img src="https://files.protocols.io/a.png" onerror="alert(2)"><img src="/relative.png"><img src="https://evil.example/b.png">
        <img src="https://content.protocols.io/files/c.jpg" srcset="/s.png 2x"><a href="/teams" target="_top">Linked label</a>
        <a href="javascript:alert(3)">js</a><form action="/f"><input name="q"><button formaction="/g">b</button></form><iframe src="/x"></iframe>
        <p xlink:href="/xl" style="background:url(/st.png)">styled</p><svg><a xlink:href="/svg-link">svgtext</a></svg>
        <video src="https://files.protocols.io/v.mp4" poster="/poster.png"></video><input type="image" src="/input.png">
        <td background="/bg.png">cell</td>
        <picture data-src="https://content.protocols.io/files/fig.jpg"><source srcSet="https://content.protocols.io/files/fig.jpg"/><img src="https://content.protocols.io/files/fig.jpg" alt="Figure"/></picture>
        <picture><img src="/pic-relative.png"></picture></body></html>
      HTML
    end

    def show(uri)
      get :show, params: { team_id: team.id, protocol_source: 'protocolsio/v3', protocol_id: uri }, format: :json
    end

    it 'fetches the public page without the token and returns cleaned HTML' do
      stub = stub_request(:get, 'https://www.protocols.io/view/synthetic-protocol-abc123.html')
             .with { |req| !req.headers.key?('Authorization') }
             .to_return(status: 200, body: page, headers: { 'Content-Type' => 'text/html; charset=utf-8' })
      show('synthetic-protocol-abc123')
      expect(response).to have_http_status(:success)
      json = JSON.parse(response.body)
      expect(json['base_uri']).to eq 'https://www.protocols.io'
      html = json['html']
      expect(html).to include('Synthetic protocol', 'Step one text', 'Linked label',
                              'src="https://files.protocols.io/a.png"', 'src="https://content.protocols.io/files/c.jpg"',
                              'src="https://content.protocols.io/files/fig.jpg"')
      expect(html).to include('svgtext', 'styled')
      %w(<script <style <link <iframe <svg <video <input <form <button style= poster background onclick onerror href= srcset
         action= javascript: /relative.png evil.example v.mp4 /xl /st.png <picture <source pic-relative).each do |bad|
        expect(html).not_to include(bad)
      end
      expect(stub).to have_been_requested.once
    end

    it 'shows an empty preview for a page beyond the parser limits' do
      stub_request(:get, 'https://www.protocols.io/view/deep.html')
        .to_return(status: 200, body: '<div>' * 1000, headers: { 'Content-Type' => 'text/html' })
      show('deep')
      expect(response).to have_http_status(:success)
      expect(JSON.parse(response.body)['html']).to eq ''
    end

    it 'takes the media type exactly (case-insensitive), not as a prefix' do
      stub_request(:get, 'https://www.protocols.io/view/upper.html')
        .to_return(status: 200, body: '<p>x</p>', headers: { 'Content-Type' => 'Text/HTML; charset=UTF-8' })
      stub_request(:get, 'https://www.protocols.io/view/htmlx.html')
        .to_return(status: 200, body: '<p>x</p>', headers: { 'Content-Type' => 'text/htmlx' })
      show('upper')
      expect(response).to have_http_status(:success)
      show('htmlx')
      expect(response).to have_http_status(:bad_request)
    end

    it 'keeps a local failure after the fetch a server error' do
      stub_request(:get, 'https://www.protocols.io/view/local-defect.html')
        .to_return(status: 200, body: '<p>x</p>', headers: { 'Content-Type' => 'text/html' })
      allow(controller).to receive(:render).and_call_original
      allow(controller).to receive(:render).with(hash_including(json: hash_including(:base_uri))).and_raise(TypeError, 'local defect')
      expect { show('local-defect') }.to raise_error(TypeError, 'local defect')
    end

    it 'keeps a cleaning failure a server error' do
      stub_request(:get, 'https://www.protocols.io/view/clean-defect.html')
        .to_return(status: 200, body: '<p>x</p>', headers: { 'Content-Type' => 'text/html' })
      allow(OpenbenchTaskLayout::ProtocolsIo).to receive(:clean_preview).and_raise(NoMethodError, 'cleaning defect')
      expect { show('clean-defect') }.to raise_error(NoMethodError, 'cleaning defect')
    end

    it 'refuses another source, without a request' do
      get :show, params: { team_id: team.id, protocol_source: 'other/v9', protocol_id: 'synthetic-protocol-abc123' }, format: :json
      expect(response).to have_http_status(:bad_request)
      expect(WebMock::RequestRegistry.instance.requested_signatures.hash).to be_empty
    end

    it 'refuses identifiers that are not a protocols.io uri, without a request' do
      ['../x', 'a?b', 'a/b', 'a#b', 'a.b', '%2e%2e', '', 'a b'].each do |uri|
        show(uri)
        expect(response).to have_http_status(:bad_request)
      end
      expect(WebMock::RequestRegistry.instance.requested_signatures.hash).to be_empty
    end

    it 'does not follow a redirect and refuses a non-HTML answer' do
      redirect = stub_request(:get, 'https://www.protocols.io/view/redirected.html')
                 .to_return(status: 302, headers: { 'Location' => 'https://evil.example/' })
      other = stub_request(:get, 'https://evil.example/')
      json = stub_request(:get, 'https://www.protocols.io/view/json-answer.html')
             .to_return(status: 200, body: '{}', headers: { 'Content-Type' => 'application/json' })
      show('redirected')
      expect(response).to have_http_status(:bad_request)
      show('json-answer')
      expect(response).to have_http_status(:bad_request)
      expect(redirect).to have_been_requested.once
      expect(json).to have_been_requested.once
      expect(other).not_to have_been_requested
    end

    it 'is closed without the token' do
      without_token
      show('synthetic-protocol-abc123')
      expect(response).to have_http_status(:forbidden)
    end
  end

  describe 'GET new (detail)' do
    let(:fixture) { file_fixture('protocol_importers/protocols_io/v3/single_protocol.json').read }

    def build(id)
      get :new, params: { team_id: team.id, protocol_source: 'protocolsio/v3', protocol_client_id: id }
    end

    it 'calls the API with the bearer and shows the files note' do
      create(:viewer_role) unless UserRole.find_predefined_viewer_role
      stub = stub_request(:get, %r{\Ahttps://www\.protocols\.io/api/v3/+protocols/9876\z})
             .with(headers: { 'Authorization' => 'Bearer obt-dummy-bearer' })
             .to_return(status: 200, body: fixture, headers: { 'Content-Type' => 'application/json' })
      build('9876')
      expect(response).to have_http_status(:success)
      expect(JSON.parse(response.body)['html']).to include('obt-protocols-io-files-note')
      expect(stub).to have_been_requested.once
    end

    it 'never writes the bearer to the API client log' do
      client = ProtocolImporters::ProtocolsIo::V3::ApiClient
      io = StringIO.new
      saved = client.default_options[:logger]
      client.default_options[:logger] = Logger.new(io) # core's level and format kept
      stub_request(:get, PIO_API).to_return(status: 200, body: fixture, headers: { 'Content-Type' => 'application/json' })
      create(:viewer_role) unless UserRole.find_predefined_viewer_role
      build('9876')
      expect(io.string).to include('GET /protocols/9876')
      expect(io.string).not_to include('obt-dummy-bearer')
    ensure
      client.default_options[:logger] = saved
    end

    it 'refuses a protocol that protocols.io does not mark public (private or no flag)' do
      create(:viewer_role) unless UserRole.find_predefined_viewer_role
      [0, nil].each_with_index do |flag, i|
        data = JSON.parse(fixture)
        flag.nil? ? data['protocol'].delete('public') : data['protocol']['public'] = flag
        stub_request(:get, %r{\Ahttps://www\.protocols\.io/api/v3/+protocols/77#{i}\z})
          .to_return(status: 200, body: data.to_json, headers: { 'Content-Type' => 'application/json' })
        build("77#{i}")
        expect(response).to have_http_status(:bad_request)
        expect(JSON.parse(response.body)).not_to have_key('html')
      end
    end

    it 'answers 400 to syntactically invalid JSON (one request)' do
      api = stub_request(:get, %r{\Ahttps://www\.protocols\.io/api/v3/+protocols/557\z})
            .to_return(status: 200, body: '{"status_code": 0, "protocol": ', headers: { 'Content-Type' => 'application/json' })
      build('557')
      expect(response).to have_http_status(:bad_request)
      expect(api).to have_been_requested.once
    end

    it 'keeps a local failure (outside the protocols.io client) a server error, not an upstream 400' do
      create(:viewer_role) unless UserRole.find_predefined_viewer_role
      stub_request(:get, PIO_API).to_return(status: 200, body: fixture, headers: { 'Content-Type' => 'application/json' })
      allow(controller).to receive(:render_to_string).and_raise(NoMethodError, 'local template defect')
      expect { build('9876') }.to raise_error(NoMethodError, 'local template defect')
    end

    it 'answers 400 to a malformed API answer (one request)' do
      api = stub_request(:get, %r{\Ahttps://www\.protocols\.io/api/v3/+protocols/556\z})
            .to_return(status: 200, body: '<html>maintenance</html>', headers: { 'Content-Type' => 'text/html' })
      build('556')
      expect(response).to have_http_status(:bad_request)
      expect(api).to have_been_requested.once
    end

    it 'refuses a malformed id without a request' do
      ['1/../x', '1?x=1', '1#x', '..', '1 2'].each do |id|
        build(id)
        expect(response).to have_http_status(:bad_request)
      end
      expect(WebMock::RequestRegistry.instance.requested_signatures.hash).to be_empty
    end

    it 'does not follow an API redirect (400, one request)' do
      api = stub_request(:get, %r{\Ahttps://www\.protocols\.io/api/v3/+protocols/555\z})
            .to_return(status: 301, headers: { 'Location' => 'https://evil.example/steal' })
      other = stub_request(:get, %r{\Ahttps://evil\.example/})
      build('555')
      expect(response).to have_http_status(:bad_request)
      expect(JSON.parse(response.body)['errors']).to have_key('api_response_error')
      expect(api).to have_been_requested.once
      expect(other).not_to have_been_requested
    end

    it 'is closed without the token' do
      without_token
      build('9876')
      expect(response).to have_http_status(:forbidden)
    end
  end

  describe 'GET index (search)' do
    it 'does not follow an API redirect (400, one request)' do
      api = stub_request(:get, PIO_API).to_return(status: 302, headers: { 'Location' => 'https://evil.example/steal' })
      other = stub_request(:get, %r{\Ahttps://evil\.example/})
      get :index, params: { team_id: team.id, protocol_source: 'protocolsio/v3', key: 'PCR' }
      expect(response).to have_http_status(:bad_request)
      expect(JSON.parse(response.body)['errors']).to have_key('api_response_error')
      expect(api).to have_been_requested.once
      expect(other).not_to have_been_requested
    end

    it 'answers 400 to syntactically invalid JSON (one request)' do
      api = stub_request(:get, PIO_API).to_return(status: 200, body: '{"items": [', headers: { 'Content-Type' => 'application/json' })
      get :index, params: { team_id: team.id, protocol_source: 'protocolsio/v3', key: 'PCR' }
      expect(response).to have_http_status(:bad_request)
      expect(api).to have_been_requested.once
    end

    it 'answers 400 to a malformed API answer (one request)' do
      api = stub_request(:get, PIO_API).to_return(status: 200, body: '{"items": 5}', headers: { 'Content-Type' => 'application/json' })
      get :index, params: { team_id: team.id, protocol_source: 'protocolsio/v3', key: 'PCR' }
      expect(response).to have_http_status(:bad_request)
      expect(api).to have_been_requested.once
    end

    it 'is closed without the token, without a request' do
      without_token
      get :index, params: { team_id: team.id, protocol_source: 'protocolsio/v3', key: 'PCR' }, format: :json
      expect(response).to have_http_status(:forbidden)
      expect(WebMock::RequestRegistry.instance.requested_signatures.hash).to be_empty
    end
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
    expect(JSON.parse(response.body)['html']).to match(/<iframe[^>]*class=["']preview-iframe["'][^>]*sandbox=["']allow-same-origin["']|<iframe[^>]*sandbox=["']allow-same-origin["'][^>]*class=["']preview-iframe["']/)
  end
end

describe 'script/check_protocols_io.rb', type: :model do
  include_context 'obt protocols.io'

  let(:script) { OpenbenchTaskLayout::Engine.root.join('script/check_protocols_io.rb').to_s }
  let(:list) { file_fixture('protocol_importers/protocols_io/v3/protocols.json').read }
  let(:detail) { file_fixture('protocol_importers/protocols_io/v3/single_protocol.json').read }
  let(:json) { { 'Content-Type' => 'application/json' } }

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

  before do
    create :team, created_by: create(:user)
    stub_request(:get, %r{\Ahttps://www\.protocols\.io/api/v3/+publications}).to_return(status: 200, body: list, headers: json)
    stub_request(:get, %r{\Ahttps://www\.protocols\.io/api/v3/+protocols\?}).to_return(status: 200, body: list, headers: json)
  end

  it 'passes with working answers (4 requests, nothing saved)' do
    detail_stub = stub_request(:get, %r{\Ahttps://www\.protocols\.io/api/v3/+protocols/22532\z})
                  .with(headers: { 'Authorization' => 'Bearer obt-dummy-bearer' })
                  .to_return(status: 200, body: detail, headers: json)
    page = stub_request(:get, 'https://www.protocols.io/view/producing-rooted-cassava-plantlets-for-use-in-pot-z9cf92w.html')
           .with { |req| !req.headers.key?('Authorization') }
           .to_return(status: 200, body: "<h1>Producing rooted cassava plantlets for use in pot experiments</h1><p>#{'Navigation footer text. ' * 20}</p>" \
                                     '<p>Harvest fresh culture(s) at room temperature and count cells.</p>',
                      headers: { 'Content-Type' => 'text/html' })
    status, out = nil
    expect { status, out = run_check }.not_to change(Protocol, :count)
    expect(status).to be_nil.or eq(0)
    expect(out.lines.last).to eq "PROTOCOLS_IO_OK\n"
    expect(page).to have_been_requested.once
    expect(detail_stub).to have_been_requested.once
    expect(a_request(:get, %r{/api/v3/+publications}).with(headers: { 'Authorization' => 'Bearer obt-dummy-bearer' })).to have_been_made.once
    expect(a_request(:get, %r{/api/v3/+protocols\?.*key=PCR}).with(headers: { 'Authorization' => 'Bearer obt-dummy-bearer' }))
      .to have_been_made.once
    expect(WebMock::RequestRegistry.instance.requested_signatures.hash.values.sum).to eq 4
    expect(out).not_to include('obt-dummy-bearer')
  end

  it 'fails with a stable label on a malformed search hit, without further requests' do
    bad = JSON.parse(list)
    bad['items'][0]['uri'] = '../x'
    stub_request(:get, %r{\Ahttps://www\.protocols\.io/api/v3/+protocols\?}).to_return(status: 200, body: bad.to_json, headers: json)
    status, out = run_check
    expect(status).to eq 1
    expect(out.lines.last).to eq "PROTOCOLS_IO_FAILED search \"PCR\": first hit has no id or uri\n"
    expect(WebMock::RequestRegistry.instance.requested_signatures.hash.values.sum).to eq 2
  end

  it 'fails with a stable label without a team' do
    allow(Team).to receive(:order).and_return(Team.none)
    status, out = run_check
    expect(status).to eq 1
    expect(out.lines.last).to eq "PROTOCOLS_IO_FAILED setup: no user or team in this database\n"
  end

  it 'fails with a stable label when the detail call is refused' do
    stub_request(:get, %r{\Ahttps://www\.protocols\.io/api/v3/+protocols/22532\z})
      .to_return(status: 400, body: { status_code: 1218, error_message: 'x' }.to_json, headers: json)
    status, out = run_check
    expect(status).to eq 1
    expect(out.lines.last).to eq "PROTOCOLS_IO_FAILED protocol 22532: invalid_token\n"
  end

  it 'fails with a stable label when the preview is not usable' do
    stub_request(:get, %r{\Ahttps://www\.protocols\.io/api/v3/+protocols/22532\z}).to_return(status: 200, body: detail, headers: json)
    stub_request(:get, %r{\Ahttps://www\.protocols\.io/view/}).to_return(status: 302, headers: { 'Location' => 'https://evil.example/' })
    status, out = run_check
    expect(status).to eq 1
    expect(out.lines.last).to start_with('PROTOCOLS_IO_FAILED preview producing-rooted-cassava-plantlets-for-use-in-pot-z9cf92w: ')
  end

  it 'fails when the page is not the protocol (e.g. a generic error page answered with 200)' do
    stub_request(:get, %r{\Ahttps://www\.protocols\.io/api/v3/+protocols/22532\z}).to_return(status: 200, body: detail, headers: json)
    stub_request(:get, %r{\Ahttps://www\.protocols\.io/view/})
      .to_return(status: 200, body: '<h1>Something went wrong</h1>', headers: { 'Content-Type' => 'text/html' })
    status, out = run_check
    expect(status).to eq 1
    expect(out.lines.last).to end_with(": page does not show the protocol title\n")
  end

  it 'fails when the page shows the title but none of the steps (even with plenty of other text)' do
    stub_request(:get, %r{\Ahttps://www\.protocols\.io/api/v3/+protocols/22532\z}).to_return(status: 200, body: detail, headers: json)
    stub_request(:get, %r{\Ahttps://www\.protocols\.io/view/})
      .to_return(status: 200, body: "<h1>Producing rooted cassava plantlets for use in pot experiments</h1><p>Steps failed to load.</p>#{'<p>Footer and navigation text.</p>' * 40}",
                 headers: { 'Content-Type' => 'text/html' })
    status, out = run_check
    expect(status).to eq 1
    expect(out.lines.last).to end_with(": page has no protocol content\n")
  end

  it 'fails without step descriptions even with plenty of page text (no fallback to page length)' do
    data = JSON.parse(detail)
    data['protocol']['steps'].each { |st| st['components'].each { |c| c['source']['description'] = 'x' if c['type_id'] == 1 } }
    stub_request(:get, %r{\Ahttps://www\.protocols\.io/api/v3/+protocols/22532\z}).to_return(status: 200, body: data.to_json, headers: json)
    stub_request(:get, %r{\Ahttps://www\.protocols\.io/view/})
      .to_return(status: 200, body: "<h1>Producing rooted cassava plantlets for use in pot experiments</h1>#{'<p>Footer text.</p>' * 40}",
                 headers: { 'Content-Type' => 'text/html' })
    status, out = run_check
    expect(status).to eq 1
    # (the built steps still carry component text such as amounts, so either refusal may apply; never OK)
    expect(out.lines.last).to match(/\APROTOCOLS_IO_FAILED preview .*: (page has no protocol content|the protocol has no step text to compare)\n\z/)
  end

  it 'does not take the title as evidence of a step' do
    data = JSON.parse(detail)
    data['protocol']['steps'].each do |st|
      st['components'].each { |c| c['source']['description'] = 'Producing rooted cassava plantlets now' if c['type_id'] == 1 }
    end
    stub_request(:get, %r{\Ahttps://www\.protocols\.io/api/v3/+protocols/22532\z}).to_return(status: 200, body: data.to_json, headers: json)
    stub_request(:get, %r{\Ahttps://www\.protocols\.io/view/})
      .to_return(status: 200, body: '<h1>Producing rooted cassava plantlets for use in pot experiments</h1><p>Steps failed to load.</p>',
                 headers: { 'Content-Type' => 'text/html' })
    status, out = run_check
    expect(status).to eq 1
    expect(out.lines.last).to start_with('PROTOCOLS_IO_FAILED preview ')
  end

  it 'reports DISABLED with exit 3 without the token' do
    without_token
    status, out = run_check
    expect(status).to eq 3
    expect(out).to start_with('PROTOCOLS_IO_DISABLED')
  end
end
