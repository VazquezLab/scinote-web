# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# SYNTHETIC protocols.io v4 detail (content_format=json) for the add-on's specs: invented text only (no protocols.io content),
# reproducing the structures and quirks seen in real answers: Draft.js rich text in every field, atomic entity blocks,
# tables (cellsMeta in both formats, mergeCells in both formats, ragged rows, colTitles, legends as object and as JSON string,
# printData vs data and an empty printData with data, i.e. the case the API's HTML rendered as "%s"), every component type,
# nested lists, bold / italic / sup / sub / code styles, code blocks, alignment, headers, null range lists, a
# {"blocks":null,"entityMap":null} legend, images on both file hosts and elsewhere, step numbers 1 / 1.1 / 2 with sections.
module ObtPioFixture
  module_function

  # [offset, length] of `part` in `text`, in code points (Draft.js offsets)
  def at(text, part)
    i = text.index(part) or raise "#{part.inspect} not in #{text.inspect}"
    [text[0...i].chars.size, part.chars.size]
  end

  # block(text, type:, styles: [[style, part]], entities: [[key, part]])
  def block(text, type: 'unstyled', depth: 0, styles: [], entities: [], null_ranges: false)
    { 'key' => "k#{text.hash.abs.to_s(36)[0, 5]}", 'text' => text, 'type' => type, 'depth' => depth,
      'inlineStyleRanges' => null_ranges ? nil : styles.map { |s, part| { 'style' => s, 'offset' => at(text, part)[0], 'length' => at(text, part)[1] } },
      'entityRanges' => null_ranges ? nil : entities.map { |k, part| { 'key' => k, 'offset' => at(text, part)[0], 'length' => at(text, part)[1] } },
      'data' => {} }
  end

  def atomic(key)
    { 'key' => "a#{key}", 'text' => ' ', 'type' => 'atomic', 'depth' => 0, 'inlineStyleRanges' => [],
      'entityRanges' => [{ 'key' => key, 'offset' => 0, 'length' => 1 }], 'data' => {} }
  end

  def doc(blocks, map = {})
    { 'blocks' => blocks, 'entityMap' => map.transform_keys(&:to_s) }
  end

  def json(blocks, map = {})
    doc(blocks, map).to_json
  end

  # plain paragraphs as a Draft JSON string
  def paragraphs(*texts)
    json(texts.map { |t| block(t) })
  end

  def entity(type, data)
    { 'type' => type, 'mutability' => 'MUTABLE', 'data' => data }
  end

  UNITS = [{ 'id' => 1, 'name' => 'µL' }, { 'id' => 2, 'name' => 'mL' }, { 'id' => 10, 'name' => '°C' },
           { 'id' => 29, 'name' => 'micromolar (µM)' }, { 'id' => 32, 'name' => 'Room temperature' },
           { 'id' => 34, 'name' => 'x g' }, { 'id' => 165, 'name' => 'On ice' }].freeze

  def step_a
    thaw = 'Thaw the synthetic buffer QX on ice before use: add 25 here and keep cold.'
    emoji = '🧪 Bold after an astral character, then a mark.'
    links = 'See the sheet, notes, top, js link, protocol-relative and external.'
    json(
      [block(thaw, styles: [['bold', 'synthetic buffer QX'], ['italic', 'QX'], ['unknown-style', 'Thaw']],
                   entities: [[0, '25'], [1, 'on ice']]),
       block(emoji, styles: [%w(bold Bold)], entities: [[2, 'mark']]),
       block('H2O and 10-3 dilution', styles: [%w(sub 2), %w(sup -3)]),
       block('Heading for the synthetic part', type: 'header-two'),
       block('First instruction', type: 'ordered-list-item'),
       block('Nested instruction', type: 'ordered-list-item', depth: 1),
       block('Second instruction', type: 'ordered-list-item'),
       block('Loose bullet', type: 'unordered-list-item'),
       block('Centred line', type: 'align-center'),
       block('Range lists are null here', null_ranges: true),
       block(links, entities: [[3, 'the sheet'], [4, 'notes'], [5, 'top'], [6, 'js link'], [7, 'protocol-relative'], [8, 'external']]),
       block(''),
       atomic(9), atomic(10), atomic(11),
       block('Unknown block type kept as text', type: 'fancy-block')],
      0 => entity('amount', 'amount' => '25', 'unit' => 1, 'label' => ''),
      1 => entity('temperature', 'temperature' => '', 'unit' => 165),
      2 => entity('link', 'url' => 'https://example.org/mark'),
      3 => entity('link', 'url' => '/files/obt-synthetic.pdf'),
      4 => entity('link', 'url' => 'notes.html'),
      5 => entity('link', 'url' => '#top'),
      6 => entity('link', 'url' => 'javascript:alert(1)'),
      7 => entity('link', 'url' => '//evil.example/x'),
      8 => entity('link', 'url' => 'https://example.org/obt'),
      9 => entity('image', 'source' => 'https://files.protocols.io/files/obt-gel.png', 'original_name' => 'Gel image', 'width' => 300.5,
                           'is_video' => false, 'legend' => json([block('Gel caption line one.'), block('Gel caption line two.')])),
      10 => entity('image', 'source' => 'https://evil.example/t.png', 'original_name' => 'Foreign figure', 'legend' => nil),
      11 => entity('image', 'source' => 'https://content.protocols.io/files/obt-signed.png?X-Amz-Signature=obtsig123',
                            'original_name' => 'Signed figure', 'legend' => '{"blocks":null,"entityMap":null}')
    )
  end

  def step_b
    spin = 'Centrifuge the synthetic lysate briefly: spin, spin2, wait, overnight, add QX-reagent, hidden reagent, ' \
           'to conc, store.'
    json(
      [block(spin, entities: [[0, 'spin'], [1, 'spin2'], [2, 'wait'], [3, 'overnight'], [4, 'QX-reagent'], [5, 'hidden reagent'],
                               [6, 'conc'], [7, 'store']]),
       block('Keep cold', type: 'unordered-list-item')],
      0 => entity('centrifuge', 'centrifuge' => '1000', 'unit' => 34, 'temperature' => '4', 'temperatureUnit' => 10, 'duration' => 300),
      1 => entity('centrifuge', 'centrifuge' => '500', 'unit' => 34, 'temperature' => '', 'temperatureUnit' => 10, 'duration' => 0),
      2 => entity('duration', 'duration' => '3661', 'preset' => []),
      3 => entity('duration', 'duration' => 0, 'preset' => 'Overnight'),
      4 => entity('reagents', 'name' => 'Synthetic reagent QX', 'url' => 'https://example.org/qx', 'sku' => 'QX-7',
                              'vendor' => { 'name' => 'Fictional Supplies' }, 'is_public' => true),
      5 => entity('reagents', 'name' => 'Private reagent', 'sku' => 'PR-1', 'vendor' => { 'name' => 'Hidden vendor' }, 'is_public' => false),
      6 => entity('concentration', 'concentration' => '0.5', 'unit' => '29'),
      7 => entity('temperature', 'temperature' => '-20', 'unit' => 10, 'label' => 'Storage')
    )
  end

  def step_c
    rec = 'Record the synthetic dilution series below.'
    json(
      [block(rec),
       atomic(0), atomic(1), atomic(2),
       block('line one of code', type: 'code-block'), block('    indented line two', type: 'code-block'),
       atomic(3), atomic(4), atomic(5), atomic(6),
       block('Run the tool, cite the paper, get the file, get the signed file, go back, and an odd one.',
             entities: [[7, 'the tool'], [8, 'the paper'], [9, 'the file'], [10, 'the signed file'], [11, 'go back'], [12, 'odd one']]),
       atomic(13), atomic(99)],
      # table 1: colTitles, letter cellsMeta (bold, centred), array mergeCells over a blank cell, ragged row, legend object
      0 => entity('tables', 'colTitles' => %w(Dilution Volume Note), 'data' => [['10^-3', "5 µL\nthen mix", 'ok'], ['Total', '', ''], ['short']],
                            'printData' => [['10^-3', "5 µL\nthen mix", 'ok'], ['Total', '', ''], ['short']],
                            'cellsMeta' => { 'A_1' => { 'className' => '_dt-bold' }, 'B_1' => { 'className' => '_dt-h-center' } },
                            'mergeCells' => [{ 'row' => 1, 'col' => 0, 'rowspan' => 1, 'colspan' => 3 }],
                            'legend' => doc([block('Table one legend.')])),
      # table 2: empty printData, data present ("%s" case); row_col cellsMeta strings; hash mergeCells over a NON-blank cell
      1 => entity('tables', 'colTitles' => ['', ''], 'data' => [['pH < 7 & T > 4', '<script>alert(1)</script>'], ['"><img src=x onerror=alert(1)>', 'B2']],
                            'printData' => [], 'cellsMeta' => { '0_0' => '_dt-bold', '0_1' => '' },
                            'mergeCells' => { 'A2' => [2, 1] }, 'legend' => json([block('Legend as a string.')])),
      # table 3: printData with other dimensions than data -> data used; formula text never evaluated
      2 => entity('tables', 'data' => [['=SUM(A1:A2)', 'x'], %w(y z)], 'printData' => [['3']]),
      3 => entity('command', 'command_name' => 'Synthetic run', 'name' => "obt-tool --flag\n  --second", 'os_name' => 'Linux',
                             'os_version' => '', 'description' => nil),
      4 => entity('notes', doc([block('A synthetic note body.')])),
      5 => entity('safety', doc([block('Synthetic safety text.')])),
      6 => entity('result', doc([block('Expected synthetic result.'), atomic(0)],
                                0 => entity('image', 'source' => 'https://content.protocols.io/files/obt-result.jpg',
                                                     'original_name' => 'Result plot', 'legend' => json([block('Result legend.')])))),
      7 => entity('software', 'name' => 'obt-tool', 'version' => '1.2', 'os_name' => 'Linux', 'link' => 'https://example.org/tool',
                              'repository' => 'javascript:alert(1)'),
      8 => entity('citation', 'title' => 'A synthetic paper.', 'authors' => 'Fictional A, Placeholder B', 'journal' => 'J Synth',
                              'date' => '2024-01-02T00:00:00Z', 'doi' => 'https://doi.org/10.0000/obt.synthetic'),
      9 => entity('file', 'original_name' => 'obt-sheet.xls', 'source' => 'https://content.protocols.io/files/obt-sheet.xls'),
      10 => entity('file', 'original_name' => 'obt-signed.xls', 'source' => 'https://files.protocols.io/files/obt.xls?token=obtsig456'),
      11 => entity('gotostep', 'step_guid' => 'A0000000000000000000000000000001', 'title' => 'Thaw again'),
      12 => entity('smartcomponent', 'whatever' => 1),
      13 => entity('image', 'source' => 'https://content.protocols.io/files/obt-video.mp4', 'original_name' => 'Synthetic video',
                            'is_video' => true)
    )
  end

  def payload(id = 424_242)
    {
      'id' => id, 'guid' => 'D0000000000000000000000000000004', 'uri' => 'obt-synthetic-plasmid-check-abc123',
      'url' => 'https://www.protocols.io/view/obt-synthetic-plasmid-check-abc123',
      'version_uri' => 'obt-synthetic-plasmid-check-xyz789/v2',
      'title' => 'OBT synthetic plasmid check', 'public' => true, 'published_on' => 1_765_000_000, 'created_on' => 1_764_000_000,
      'version_id' => 1, 'doi' => 'dx.doi.org/10.17504/protocols.io.obtsynth/v2',
      'authors' => [{ 'name' => 'Ada Fictional', 'affiliation' => 'Example Institute' }, { 'name' => 'Bo Placeholder' }],
      'image' => { 'source' => 'https://www.protocols.io/img/default_protocol.png' },
      'units' => UNITS,
      'description' => paragraphs('A synthetic protocol used only in tests.', 'Second paragraph of the abstract.'),
      'before_start' => paragraphs('Wear gloves.'),
      'guidelines' => '',
      'warning' => paragraphs('Synthetic warning text.'),
      'disclaimer' => nil,
      'materials_text' => json([block('Buffers:'), atomic(0)],
                               0 => entity('tables', 'data' => [['Buffer A', '10 mL'], ['Buffer B', '2 mL']], 'printData' => [])),
      'protocol_references' => paragraphs('Synthetic reference list.'),
      'acknowledgements' => '',
      'materials' => [{ 'name' => 'Synthetic buffer QX', 'sku' => 'SQX-1', 'vendor' => { 'name' => 'Fictional Supplies' }, 'is_public' => true },
                      { 'name' => 'Hidden reagent ZZ', 'sku' => 'ZZ-9', 'vendor' => { 'name' => 'Unlisted vendor' }, 'is_public' => false }],
      'steps' => [
        { 'id' => 900_003, 'guid' => 'C0000000000000000000000000000003', 'previous_id' => 900_002,
          'previous_guid' => 'B0000000000000000000000000000002', 'number' => '2', 'section' => nil, 'is_substep' => false,
          'duration' => 0, 'cases' => [], 'step' => step_c },
        { 'id' => 900_001, 'guid' => 'A0000000000000000000000000000001', 'previous_id' => nil, 'previous_guid' => nil, 'number' => '1',
          'section' => '<p><strong>Preparation</strong></p>', 'section_color' => '#94EBFF', 'is_substep' => false, 'duration' => 0,
          'cases' => [], 'step' => step_a },
        { 'id' => 900_002, 'guid' => 'B0000000000000000000000000000002', 'previous_id' => 900_001,
          'previous_guid' => 'A0000000000000000000000000000001', 'number' => '1.1', 'section' => '<p>Preparation</p>', 'is_substep' => true,
          'duration' => 987_654, 'cases' => nil, 'step' => step_b }
      ],
      'stats' => { 'number_of_steps' => 3 }
    }
  end

  def answer(id = 424_242)
    { 'payload' => payload(id), 'status_code' => 0 }
  end
end
