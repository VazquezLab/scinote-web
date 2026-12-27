# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Spreadsheet preview in the file viewer: GET /obt/files/:id/sheet_preview (sheet_previews_controller.rb, sheet_preview.rb).
# Run only through .trial/bin/guards.sh.
load File.expand_path('inventory_helpers.rb', __dir__)
require 'caxlsx'

TASK = task
RESULT = TASK.results.create!(name: uniq('Result'), user: U, last_modified_by: U)
def attach(name, bytes, type = 'text/csv')
  a = RESULT.assets.create!(created_by: U, last_modified_by: U, team: TEAM)
  a.file.attach(io: StringIO.new(bytes), filename: name, content_type: type)
  a
end
def preview(asset, sheet = nil, client: WEB) = client.call(:get, "/obt/files/#{asset.id}/sheet_preview#{"?sheet=#{sheet}" if sheet}")
def rows(res) = json(res)['rows']

def xlsx_bytes
  pkg = Axlsx::Package.new
  pkg.workbook.add_worksheet(name: 'Qubit') do |ws|
    ws.add_row(['Sample', 'Conc (ng/uL)', 'Date', 'Twice'])
    ws.add_row(['D0101 A-PIC r1', 101.5, Date.new(2027, 1, 27), '=B2*2'])
    ws.add_row(['D0102 A-PIC r1', 9.25, Date.new(2027, 1, 28), '=B3*2'])
  end
  pkg.workbook.add_worksheet(name: 'UV-vis') { |ws| ws.add_row(%w(Well A260)); ws.add_row(['A1', 0.5]) }
  pkg.to_stream.read
end

# a zip whose one entry inflates far past the limits (written in chunks, ~100 KB compressed)
def zip_bomb
  io = Zip::OutputStream.write_buffer do |zip|
    zip.put_next_entry('[Content_Types].xml'); zip.write('<Types/>')
    zip.put_next_entry('xl/worksheets/sheet1.xml')
    chunk = '0' * (1024 * 1024)
    120.times { zip.write(chunk) }
  end
  io.string
end

section '1. CSV variants' do
  res = preview(attach('qubit.csv', "Sample,Conc\nA1,101.5\nA2,\"9,25\"\n"))
  check 'comma CSV: rows and columns', res.code == '200' && rows(res) == [%w(Sample Conc), %w(A1 101.5), ['A2', '9,25']] && json(res)['columns'] == 2, res.body[0, 200]
  res = preview(attach('eu.csv', "Sample;Conc\nA1;101,5\n"))
  check 'semicolon CSV sniffed', rows(res) == [%w(Sample Conc), ['A1', '101,5']] && json(res)['separator'] == ';', res.body[0, 200]
  res = preview(attach('plate.tsv', "Well\tA260\nA1\t0.5\n", 'text/tab-separated-values'))
  check 'TSV', rows(res) == [%w(Well A260), %w(A1 0.5)], res.body[0, 200]
  res = preview(attach('export.txt', "Well\tA260, raw\nA1\t0.5\n", 'text/plain'))
  check 'TXT prefers tab (as core import), commas stay inside cells', rows(res) == [['Well', 'A260, raw'], %w(A1 0.5)], res.body[0, 200]
  res = preview(attach('bom.csv', "\xEF\xBB\xBFSample,Conc\nA1,1\n".b))
  check 'UTF-8 BOM stripped', rows(res)&.first == %w(Sample Conc), rows(res)&.first
  res = preview(attach('latin.csv', "Probe,Temp\nµ-1,37°C\n".encode('Windows-1252').b))
  check 'Windows-1252 read as text', rows(res)&.last == ['µ-1', '37°C'], rows(res)
  res = preview(attach('u16.txt', ("\uFEFF" + "Well\tA260\nA1\t0.5\n").encode('UTF-16LE').b, 'text/plain'))
  check 'UTF-16LE with BOM', rows(res) == [%w(Well A260), %w(A1 0.5)], rows(res)
  res = preview(attach('quoted.csv', "Sample,Note\nA1,\"two\nlines\"\nA2,x,extra\n"))
  check 'quoted newline kept in one cell, ragged row kept', rows(res) == [%w(Sample Note), ["A1", "two\nlines"], %w(A2 x extra)] && json(res)['columns'] == 3, rows(res)
  res = preview(attach('xss.csv', "<img src=x onerror=alert(1)>,b\n"))
  check 'markup is returned as plain text (the grid shows text)', rows(res)&.first&.first == '<img src=x onerror=alert(1)>', rows(res)
end

section '2. Limits and refusals' do
  big = "#{(0...150).map { |i| "c#{i}" }.join(',')}\n" + ("1,#{'x' * 600}\n" * 2_100)
  res = preview(attach('big.csv', big))
  t = json(res)['truncated'] || {}
  check 'rows cut at 2,000, columns at 100, flagged', rows(res)&.size == 2_000 && json(res)['columns'] == 100 && t['rows'] && t['columns'], [rows(res)&.size, json(res)['columns'], t]
  check 'a long cell cut to 500 characters', rows(res)&.dig(1, 1)&.length == 500 && rows(res).dig(1, 1).end_with?('…'), rows(res)&.dig(1, 1)&.length
  res = preview(attach('binary.csv', "PK\x00\x01\x02garbage".b))
  check 'binary file -> message, not a 500', res.code == '422' && json(res)['error'].to_s.include?('not a text table'), [res.code, res.body[0, 120]]
  res = preview(attach('longline.csv', 'a' * (1024 * 1024 + 10)))
  check 'a line over 1 MB -> message', res.code == '422', res.code
  res = preview(attach('bomb.xlsx', zip_bomb, 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'))
  check 'zip bomb refused by the real decompressed size', res.code == '422' && json(res)['error'].to_s.include?('too large'), [res.code, res.body[0, 120]]
  res = preview(attach('notzip.xlsx', 'not a zip at all', 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'))
  check 'broken workbook -> message', res.code == '422', [res.code, res.body[0, 120]]
  res = preview(attach('pic.png', "\x89PNG\r\n\x1a\n".b, 'image/png'))
  check 'not a spreadsheet -> 204 (viewer left alone)', res.code == '204', res.code
  empty = RESULT.assets.create!(created_by: U, last_modified_by: U, team: TEAM)
  empty.file.attach(io: StringIO.new(''), filename: 'empty.csv', content_type: 'text/csv')
  check 'empty file -> 204', preview(empty).code == '204', preview(empty).code
  check 'unknown id -> 404', WEB.call(:get, '/obt/files/999999999/sheet_preview').code == '404'
end

section '3. XLSX' do
  book = attach('qubit.xlsx', xlsx_bytes, 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet')
  res = preview(book)
  r = rows(res) || []
  check 'sheet names returned, first sheet shown', json(res)['sheets'] == %w(Qubit UV-vis) && json(res)['sheet'].zero?, json(res).slice('sheets', 'sheet')
  check 'header and values as text', r[0] == ['Sample', 'Conc (ng/uL)', 'Date', 'Twice'] && r[1][0] == 'D0101 A-PIC r1' && r[1][1] == '101.5' && r[2][1] == '9.25', r.first(2)
  check 'dates as ISO', r[1][2].to_s.start_with?('2027-01-27'), r[1][2]
  res = preview(book, 1)
  check 'second sheet by index', json(res)['sheet'] == 1 && rows(res) == [%w(Well A260), %w(A1 0.5)], rows(res)
  check 'an out-of-range sheet falls back to the first', json(preview(book, 9))['sheet'].zero?
end

section '4. Who may see it: as core\'s viewer' do
  a = attach('secret.csv', "a,b\n1,2\n")
  outsider_team = Team.create!(name: uniq('Other team'), created_by: U)
  outsider = member('QA Sheet Outsider', role: UserRole.find_predefined_owner_role, team: outsider_team)
  client = Client.new.sign_in(outsider.email, PASSWORD)
  res = preview(a, client: client)
  core = client.call(:get, "/files/#{a.id}/preview")
  check 'a user outside the team gets 403, as core\'s viewer does', res.code == '403' && core.code == '403', [res.code, core.code]
  check 'the answer is not cached', preview(a).header['Cache-Control'].to_s.include?('no-store')
end

finish!
