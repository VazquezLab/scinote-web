# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# "Import from document" (lib/openbench_task_layout/protocol_import*.rb), parsers and controller boundary.
# Every document is SYNTHETIC, built by spec/protocol_import_fixtures.rb. Needs node, poppler and libvips (the app image).
# Run (test DB; MAIL_FROM only satisfies the user factory's confirmation mail):
#   .trial/bin/app.sh env RAILS_ENV=test MAIL_FROM=noreply@example.invalid \
#     bundle exec rspec addons/openbench_task_layout/spec/protocol_import_spec.rb
require 'rails_helper'
require_relative 'protocol_import_fixtures'

OBT_IMPORT = OpenbenchTaskLayout::ProtocolImport
FX = ObtImportFixture

RSpec.shared_context 'obt import parse' do
  def parse(name, data, images: [], rule: 'auto')
    OBT_IMPORT.build(FX.upload(name, data), images.map { |n, d| FX.upload(n, d) }, rule)
  end

  def md(text, **options) = parse('doc.md', text, **options)

  def blocks(draft, type) = draft.steps.flat_map { |s| s[:blocks] }.select { |b| b[:type] == type }

  def texts(draft) = blocks(draft, :text).map { |b| b[:html] }.join + draft.description
end

describe OpenbenchTaskLayout::ProtocolImport do
  include_context 'obt import parse'

  describe 'splitting' do
    it 'splits at the highest heading level used more than once and takes the single top heading as title' do
      draft = md("# My prep\n\nIntro.\n\n## One\n\ntext\n\n### Sub\n\n## Two\n\n1. a\n2. b\n")
      expect(draft.title).to eq('My prep')
      expect(draft.description).to eq('<p>Intro.</p>')
      expect(draft.steps.map { |s| s[:name] }).to eq(%w(One Two))
      expect(draft.steps.first[:blocks].first[:html]).to include('<h4>Sub</h4>')
      expect(draft.steps.last[:blocks].first[:html]).to eq('<ol><li>a</li><li>b</li></ol>')
    end

    it 'splits at numbered items without repeated headings, and repeats a long or formatted line as text' do
      long = "Mix #{'very ' * 30}well"
      draft = md("Intro\n\n1. Weigh.\n2. Add **acid**\n3. #{long}\n\n| a |\n|---|\n| 1 |\n")
      expect(draft.title).to eq('doc')
      expect(draft.steps.map { |s| s[:name] }).to eq(['Weigh', 'Add acid', "#{long[0, 79].strip}…"])
      expect(draft.steps[0][:blocks]).to be_empty
      expect(draft.steps[1][:blocks].first[:html]).to eq('<p>Add <strong>acid</strong></p>')
      expect(draft.steps[2][:blocks].map { |b| b[:type] }).to eq(%i(text table))
    end

    it 'follows a forced rule only, and puts a preamble with a table into an Overview step' do
      text = "## A\n\n1. x\n\n## B\n"
      expect(md(text, rule: 'single').steps.map { |s| s[:name] }).to eq(['doc'])
      expect(md(text, rule: 'numbered').steps.map { |s| s[:name] }).to eq(['x'])
      expect(md('just text', rule: 'headings').warnings.join).to include('imported as one step')
      draft = md("| a |\n|---|\n| 1 |\n\n## A\n\n## B\n")
      expect(draft.steps.map { |s| s[:name] }).to eq(%w(Overview A B))
      expect(draft.description).to eq('')
    end

    it 'renders an Overview preamble once' do
      draft = md("| a := 1 |\n|---|\n| |\n\n" * 11 + "![i](x.png)\n\n## A\n\n## B\n")
      expect(blocks(draft, :table).map { |t| t[:name] }.first).to eq('Table 1')
      expect(blocks(draft, :table).count { |t| t[:metadata].present? }).to eq(11)
      expect(draft.images.placeholders.size).to eq(1)
    end

    it 'keeps a table between the task items around it' do
      draft = md("- [ ] first\n\n  | a |\n  |---|\n  | 1 |\n\n- [ ] second\n- [ ] &nbsp;\n")
      expect(draft.steps.first[:blocks].map { |b| b[:type] }).to eq(%i(checklist table checklist))
      expect(blocks(draft, :checklist).map { |c| c[:items] }).to eq([['first'], ['second']])
    end

    it 'refuses too deep nesting instead of failing' do
      ["#{'> ' * 405}x", "#{'<sup>' * 405}x", "#{'*a ' * 405}x#{' a*' * 405}"].each do |text|
        expect { md(text) }.to raise_error(OBT_IMPORT::Refused, /too deeply/)
      end
    end

    it 'refuses empty documents and unknown types' do
      expect { md("\n\n") }.to raise_error(OBT_IMPORT::Refused, /empty|content/)
      expect { parse('a.doc', 'x') }.to raise_error(OBT_IMPORT::Refused, /Markdown/)
    end
  end

  describe 'Markdown text' do
    it 'never passes raw HTML through and neutralises what core would act on' do
      draft = md("x <script>alert(1)</script> <b onclick=a>y</b>\n\n`data-mce-token=\"1\"`\n\n```\n<img src=\"data:image/png;base64,AAAA\">\n```\n\n" \
                 "see [#a~rep_item~1] and [here](#obt-step-1) or [there](javascript:alert(1)) [ok](https://example.org/a)\n")
      html = texts(draft)
      expect(html).not_to match(/<script|onclick|data-mce-token=|data:image|\[#|javascript:|obt-step/i)
      expect(html).to include('<a href="https://example.org/a">ok</a>', 'here', 'there')
      expect(draft.warnings.join).to include('Raw HTML')
    end

    it 'keeps arithmetic, tildes and powers readable in text and cells' do
      draft = md("2*3*4 and ~5 to ~10, H~2~O, 10<sup>6</sup>\n\n| a | b |\n|---|---|\n| 2*3*4 | 10<sup>6</sup> ~x~ |\n")
      expect(texts(draft)).to include('2*3*4', '~5 to ~10, H~2~O', '10<sup>6</sup>')
      expect(blocks(draft, :table).first[:rows][1]).to eq(['2*3*4', '10^6 ~x~'])
    end

    it 'reads emphasis and tildes next to non-ASCII characters' do
      draft = md("**37**\u00B0C, **50**\u00B5L \u2014*important*\u2014 ~\u00B5~ \u00B5*x*\u00B5 2*3*4\n")
      expect(texts(draft)).to include("<strong>37</strong>\u00B0C", "<strong>50</strong>\u00B5L", '<em>important</em>', "~\u00B5~", '2*3*4')
    end

    it 'survives a NUL byte in a file name and deep nesting in an image alt text' do
      upload = Struct.new(:original_filename, :tempfile)
      expect(OBT_IMPORT.build(upload.new("a\0b.md", FX.upload('x.md', 'x').tempfile), [], 'auto').title).to eq('ab')
      expect { md("![#{'*a ' * 500}x#{' a*' * 500}](p.png)") }.to raise_error(OBT_IMPORT::Refused, /too deeply/)
    end

    it 'makes task lists checklists and skips blank items' do
      draft = md("1. s\n\n- [ ] one\n- [x] two\n- [ ]  \n")
      expect(blocks(draft, :checklist).first[:items]).to eq(%w(one two))
    end

    it 'refuses over-long checklist items' do
      expect { md("- [ ] #{'x' * 10_001}\n") }.to raise_error(OBT_IMPORT::Refused, /checklist item/)
    end
  end

  describe 'tables and formulas' do
    it 'reads header formulas with * and [ ] as typed, and empties computed cells' do
      draft = md("| MW | Vol | Mass := [MW]\\*[Vol]*[MW] |\n|--|--|--|\n| 2 | 3 | 7 |\n")
      table = blocks(draft, :table).first
      expect(table[:rows]).to eq([%w(MW Vol Mass), ['2', '3', '']])
      expect(table[:metadata].dig('obtFormulas', 'columns')).to eq('Mass' => '[MW]*[Vol]*[MW]')
      expect(draft.warnings.join).to include('computed columns')
    end

    it 'writes rejected formulas under the table and keeps the rest' do
      draft = md("| a | b := [a]*2 | c := [zz] + | d := [c]+1 | e := [e] | f[x] := 1 | g := 1 | g := 2 |\n#{'|--' * 8}|\n| 1 |#{' |' * 7}\n")
      table = blocks(draft, :table).first
      expect(table[:metadata].dig('obtFormulas', 'columns').keys).to contain_exactly('b', 'd')
      note = blocks(draft, :text).last[:html]
      expect(note).to include('c := [zz] +', 'e := [e]', 'f[x] := 1', 'g := 1', 'g := 2')
      expect(table[:rows].first).to eq(['a', 'b', 'c', 'd', 'e', 'f[x]', 'g', 'g'])
    end

    it 'keeps cells that look like formulas as text' do
      draft = md("| =h | b |\n|--|--|\n| =SUM(A1) | x := y |\n")
      expect(blocks(draft, :table).first[:rows]).to eq([[' =h', 'b'], [' =SUM(A1)', 'x : = y']])
    end

    it 'drops formulas after 20 formula tables' do
      draft = md("| a := 1 |\n|---|\n| |\n\n" * 21)
      tables = blocks(draft, :table)
      expect(tables.count { |t| t[:metadata].present? }).to eq(20)
      expect(draft.warnings.join).to include('more than 20')
    end

    it 'refuses the import when the evaluator is unavailable' do
      stub_const('ENV', ENV.to_h.merge('OBT_NODE_BIN' => '/nonexistent/node'))
      expect { md("| a := 1 |\n|---|\n| |\n") }.to raise_error(OBT_IMPORT::Refused, /could not be checked/)
    end
  end

  describe 'image matching' do
    let(:png) { FX.png }

    it 'matches basenames through escapes, backslashes, queries and NFC, and lists unused files' do
      draft = md("![a](fig\\My%20Gel.png?x#y) ![a](fig\\My%20Gel.png?x#y)\n\n![b](pics/caf%65%CC%81.png)", images: [['My Gel.png', png], ["café.png", png], ['other.png', png]])
      expect(draft.images.pictures.size).to eq(3)
      expect(draft.images.unused).to eq(['other.png'])
    end

    it 'gives placeholders for case differences, duplicates, directory clashes, remote and unsupported files' do
      draft = md("![one](A.png)\n![two](dup.png)\n![three](x/s.png) ![four](y/s.png)\n![five](https://example.org/r.png \"T\")\n![six](bad.png)\n",
                 images: [['a.png', png], ['dup.png', png], ['dup.png', png], ['s.png', png], ['bad.png', '<svg/>']])
      expect(draft.images.pictures).to be_empty
      expect(draft.images.placeholders.join("\n")).to include('differs in upper / lower case', 'two attached files', 'different folders',
                                                             'web images are never downloaded', 'title: T', 'only PNG')
    end

    it 'uses an attached file for a web image, with a warning, and reads data: URIs and <img>' do
      data = "data:image/png;base64,#{Base64.strict_encode64(png)}"
      draft = md("![w](https://example.org/a/r.png)\n\n![d](#{data})\n\n<img src=\"r.png\" alt=\"raw\">\n", images: [['r.png', png]])
      # "r.png" is written both as a web address and as a plain name: two different places, so placeholders
      expect(draft.images.pictures.size).to eq(1)
      single = md('![w](https://example.org/a/r.png)', images: [['r.png', png]])
      expect(single.images.pictures.size).to eq(1)
      expect(single.warnings.join).to include('was not downloaded')
    end

    it 'caps the number of images and never puts one in a cell' do
      draft = md("#{"![i](p.png)\n" * 31}\n| ![c](p.png) |\n|--|\n| 1 |\n", images: [['p.png', png]])
      expect(draft.images.pictures.size).to eq(30)
      expect(draft.images.placeholders.join).to include('more than 30', 'table cells')
    end

    it 'moves a heading image to the start of the step text' do
      draft = md("## A ![h](p.png)\n\nbody\n\n## B\n", images: [['p.png', png]])
      expect(draft.steps.first[:name]).to eq('A')
      expect(draft.steps.first[:blocks].first[:html]).to match(/\A<p>OBTIMG\h+Q<\/p><p>body/)
    end
  end

  describe 'DOCX' do
    let(:rels) do
      FX.rel('p1', 'media/image1.png') + FX.rel('up', '../secrets/x.png') + FX.rel('ex', 'file:///etc/linked.png', external: true) +
        FX.rel('h', 'https://example.org/q', external: true)
    end

    def docx(body, **options)
      parse('doc.docx', FX.docx(body, rels: rels, extra: { 'word/media/image1.png' => FX.png }, **options), images: [['linked.png', FX.png]])
    end

    it 'reads title, headings, lists, formatting, links, tables and pictures' do
      body = FX.para(FX.run('Synthetic buffer'), style: 'Title') + FX.para(FX.run('Intro ') + FX.run('bold', '<w:b/>')) +
             FX.para(FX.run('Weigh'), style: 'H1') +
             FX.para(FX.run('10') + FX.run('6', '<w:vertAlign w:val="superscript"/>') + FX.run(' cells'), num: 1) +
             FX.para(FX.run('inner'), num: 1, level: 1) +
             "<w:p><w:hyperlink r:id=\"h\">#{FX.run('link')}</w:hyperlink><w:ins>#{FX.run(' new')}</w:ins><w:del><w:r><w:delText>old</w:delText></w:r></w:del></w:p>" +
             FX.para(FX.picture('p1', 'gel')) +
             FX.para(FX.run('Mix'), style: 'H1') +
             "<w:tbl><w:tr>#{FX.cell('MW')}#{FX.cell('Vol')}#{FX.cell('Mass := [MW]*[Vol]')}</w:tr>" \
             "<w:tr>#{FX.cell('2')}#{FX.cell('3', '<w:vMerge w:val="restart"/>')}#{FX.cell('')}</w:tr></w:tbl>"
      draft = docx(body)
      expect(draft.title).to eq('Synthetic buffer')
      expect(draft.description).to eq('<p>Intro <strong>bold</strong></p>')
      expect(draft.steps.map { |s| s[:name] }).to eq(%w(Weigh Mix))
      html = draft.steps.first[:blocks].first[:html]
      expect(html).to include('<ol><li>10<sup>6</sup> cells<ul><li>inner</li></ul></li></ol>', '<a href="https://example.org/q">link</a> new')
      expect(html).not_to include('old')
      expect(draft.images.pictures.size).to eq(1)
      expect(blocks(draft, :table).first[:metadata].dig('obtFormulas', 'columns')).to eq('Mass' => '[MW]*[Vol]')
      expect(draft.warnings.join).to include('Merged')
    end

    it 'counts paragraphs and text runs separately' do
      body = FX.para(Array.new(105) { FX.run('y') }.join) * 200
      expect(texts(docx(body))).to include('y' * 105)
    end

    it 'bounds line breaks and symbol markers, and oversized text before it is parsed as HTML' do
      ['<w:br/>', '<w:sym/>'].each do |tag|
        expect { docx(FX.para("<w:r>#{tag * 200_001}</w:r>")) }.to raise_error(OBT_IMPORT::Refused, /too large/)
      end
      expect { md('<br>' * 1_100_000) }.to raise_error(OBT_IMPORT::Refused, /too long|Too long/)
    end

    it 'splits at numbered paragraphs across a table' do
      body = FX.para(FX.run('first'), num: 1) + "<w:tbl><w:tr>#{FX.cell('a')}</w:tr></w:tbl>" + FX.para(FX.run('second'), num: 1)
      draft = docx(body)
      expect(draft.steps.map { |s| s[:name] }).to eq(%w(first second))
      expect(draft.steps.first[:blocks].map { |b| b[:type] }).to eq([:table])
    end

    it 'marks what it cannot read' do
      body = FX.para('<m:oMath/>' + '<w:r><w:footnoteReference w:id="1"/></w:r><w:r><w:sym w:font="Symbol" w:char="F06D"/></w:r>' +
                     FX.run('m', '<w:rFonts w:ascii="Symbol"/>') + FX.run('L'))
      draft = docx(body)
      expect(texts(draft)).to include('[equation not imported]', '[footnote not imported]', '[symbol not imported][symbol not imported]L')
    end

    it 'does not embed cropped pictures, follow relationships out of word/media or fetch linked files' do
      body = FX.para(FX.picture('p1', 'c', crop: '<a:srcRect l="100"/>')) + FX.para(FX.picture('p1', 'z', crop: '<a:srcRect l="0"/>')) +
             FX.para(FX.picture('p1', 'pc', crop: '<a:srcRect l="0.5%"/>')) +
             FX.para(FX.picture('up', 'u')) + FX.para(FX.picture('ex', 'e', link: true))
      draft = docx(body)
      expect(draft.images.pictures.size).to eq(2) # the zero crop and the attached file named like the linked one
      expect(draft.images.placeholders.join).to include('cropped', 'alt: pc', 'not stored with the other pictures')
    end

    it 'refuses a DOCTYPE, UTF-16 XML, oversized entries and non-Word archives' do
      evil = "<?xml version=\"1.0\"?><!DOCTYPE w:document [<!ENTITY a \"aaaa\">]><w:document #{FX::W}><w:body>#{FX.para(FX.run('x'))}</w:body></w:document>"
      expect { docx('', document: evil) }.to raise_error(OBT_IMPORT::Refused, /DOCTYPE/)
      expect { docx('', document: evil.encode('UTF-16LE').b) }.to raise_error(OBT_IMPORT::Refused, /DOCTYPE|encoding/)
      expect { docx('', document: ' ' * (21 * 1024 * 1024)) }.to raise_error(OBT_IMPORT::Refused, /too large/)
      expect { parse('a.docx', FX.zip('a.txt' => 'x')) }.to raise_error(OBT_IMPORT::Refused, /not a Word/)
      expect { parse('a.docx', 'plain') }.to raise_error(OBT_IMPORT::Refused)
    end
  end

  describe 'PDF' do
    it 'splits at numbered lines, keeps the lines, marks pages with images and warns' do
      pdf = FX.pdf([['Intro line', '1. Weigh 1.5 g', 'of salt', '2. Stir', '7. not a step'], ['3. Store']], image: true)
      draft = parse('prep.pdf', pdf)
      expect(draft.title).to eq('prep')
      expect(draft.steps.map { |s| s[:name] }).to eq(['Weigh 1.5 g', 'Stir', 'Store'])
      expect(texts(draft)).to include('Intro line', 'of salt', '7. not a step', 'page 1 of the PDF')
      expect(draft.warnings.join).to include('Check every number')
    end

    it 'refuses a scan, too many pages and a non-PDF' do
      expect { parse('a.pdf', FX.pdf([[]])) }.to raise_error(OBT_IMPORT::Refused, /scan/)
      expect { parse('a.pdf', FX.pdf([['x']] * 41)) }.to raise_error(OBT_IMPORT::Refused, /41 pages/)
      expect { parse('a.pdf', 'hello') }.to raise_error(OBT_IMPORT::Refused, /not a PDF/)
    end
  end
end

describe OpenbenchTaskLayout::ProtocolImportsController, type: :controller do
  include Devise::Test::ControllerHelpers

  let!(:owner_role) { UserRole.find_by(name: 'Owner') || create(:owner_role) }
  let(:user) { create(:user) }
  let(:team) { create(:team, created_by: user) }
  let(:document) do
    "# T\n\n![d](p.png) intro\n\n## One\n\ntext ![s](p.png)\n\n| a | b := [a]*2 |\n|--|--|\n| 4 | |\n\n- [ ] check\n\ntail\n\n## Two\n"
  end

  before do
    user.confirm
    user.update!(current_team_id: team.id)
    sign_in user
    team
  end

  def send_import(action, text = document)
    post action, params: { document: FX.upload('d.md', text), images: [FX.upload('p.png', FX.png)], rule: 'auto' }
  end

  def counts = [Protocol.count, Step.count, Table.count, Checklist.count, TinyMceAsset.count, ActiveStorage::Blob.count, Activity.count]

  it 'previews without writing anything' do
    before = counts
    send_import(:preview)
    expect(response).to have_http_status(:ok)
    expect(counts).to eq(before)
  end

  it 'creates a draft with blocks in order, computed values and one blob per image occurrence' do
    send_import(:create)
    expect(response).to have_http_status(:ok), response.body
    protocol = Protocol.order(:id).last
    expect(protocol).to have_attributes(name: 'T', protocol_type: 'in_repository_draft', added_by: user, team: team)
    expect(response.parsed_body['url']).to end_with("/protocols/#{protocol.id}")
    step = protocol.steps.find_by!(position: 0)
    expect(step.step_orderable_elements.order(:position).map { |e| e.orderable.class.name }).to eq(%w(StepText StepTable Checklist StepText))
    table = step.tables.first
    expect(JSON.parse(table.contents_utf_8)['data']).to eq([%w(a b), %w(4 8)])
    assets = [protocol, step.step_orderable_elements.order(:position).first.orderable].map { |o| o.tiny_mce_assets.sole }
    expect(assets.map { |a| a.image.blob_id }.uniq.size).to eq(2)
    expect(assets.map { |a| a.image.download.bytesize }).to all(be_positive)
    expect(protocol.reload.description).to include("data-mce-token=\"#{Base62.encode(assets.first.id)}\"")
    expect(Activity.order(:id).last.type_of).to eq('import_protocol_in_repository')
  end

  it 'rolls everything back and removes written files when a later step fails' do
    keys = []
    allow_any_instance_of(ActiveStorage::Blob).to receive(:upload_without_unfurling).and_wrap_original do |original, *args|
      keys << original.receiver.key
      original.call(*args)
    end
    allow(Activities::CreateActivityService).to receive(:call).and_raise(RuntimeError, 'boom')
    before = counts
    expect { send_import(:create) }.to raise_error(RuntimeError, 'boom')
    expect(counts).to eq(before)
    expect(keys.size).to eq(2)
    expect(keys.map { |k| ActiveStorage::Blob.service.exist?(k) }).to all(be(false))
  end

  it 'respects the team image quota' do
    allow(OpenbenchTaskLayout::NoteImages).to receive(:team_bytes_limit).and_return(1)
    before = counts
    send_import(:create)
    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body['error']).to include('image storage is full')
    expect(counts).to eq(before)
  end

  it 'needs the create permission' do
    allow(controller).to receive(:can_create_protocols_in_repository?).and_return(false)
    send_import(:create)
    expect(response).to have_http_status(:forbidden)
  end

  it 'needs the create permission for the page too' do
    allow(controller).to receive(:can_create_protocols_in_repository?).and_return(false)
    get :new
    expect(response).to have_http_status(:forbidden)
  end

  it 'answers a readable error' do
    send_import(:preview, "\n")
    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body['error']).to be_present
  end
end

describe OpenbenchTaskLayout::BodyLimit do
  let(:app) { ->(_env) { [200, {}, ['ok']] } }

  def status(length, path = '/obt/protocol_imports', input = StringIO.new('x'))
    env = { 'REQUEST_METHOD' => 'POST', 'PATH_INFO' => path, 'CONTENT_LENGTH' => length, 'rack.input' => input }.compact
    [described_class.new(app).call(env).first, env['rack.input']]
  end

  it 'requires a plain declared length within 51 MiB and leaves the body in place' do
    input = StringIO.new('x')
    expect(status('1', '/obt/protocol_imports', input)).to eq([200, input])
    expect(status((51 * 1024 * 1024).to_s).first).to eq(200)
    [nil, '', '-1', '1a', ((51 * 1024 * 1024) + 1).to_s].each do |length|
      expect(status(length, '/obt//protocol_imports/preview/').first).to eq(413), length.inspect
    end
  end

  it 'keeps the other limits' do
    expect(status((65 * 1024).to_s, '/obt/images/resolve').first).to eq(413)
  end
end
