# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Synthetic records for sheet_preview_browser_check.js: one task with a Result holding a CSV, an XLSX (two sheets) and a PNG.
# Run through .trial/bin/guards-browser.sh (disposable copy only). Writes sign-in and ids to tmp/obt-sheet-browser.json (mode 0600).
load File.expand_path('inventory_helpers.rb', __dir__)
require 'caxlsx'
t = task; wait_for { UserAssignment.exists?(assignable: t, user: U) }
result = t.results.create!(name: 'QA instrument files', user: U, last_modified_by: U)
add = lambda do |name, bytes, type|
  a = result.assets.create!(created_by: U, last_modified_by: U, team: TEAM)
  a.file.attach(io: StringIO.new(bytes), filename: name, content_type: type)
  a
end
csv = "Sample,Conc (ng/uL),A260/A280\n" + [['D0101 A-PIC r1', 101.0, 2.1], ['D0102 A-PIC r1', 9.5, 1.96], ['D0104 A-PIC r1', 1000.25, 2.01]]
      .map { |r| r.join(',') }.join("\n") + "\n"
pkg = Axlsx::Package.new
pkg.workbook.add_worksheet(name: 'Qubit') { |ws| ws.add_row(%w(Sample Conc)); ws.add_row(['A1', 12.5]) }
pkg.workbook.add_worksheet(name: 'UV-vis') { |ws| ws.add_row(%w(Well A260)); ws.add_row(['B7', 0.75]) }
# label/value pairs: no header row (QA 7 found the first pair hidden as column titles)
pkg.workbook.add_worksheet(name: 'Run info') { |ws| ws.add_row(['Instrument', 'QuantStudio QA (synthetic) with a long model name']); ws.add_row(['Run date', '2027-03-09']) }
png = Base64.decode64('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==')
c = add.('qubit-qa.csv', csv, 'text/csv')
x = add.('plates-qa.xlsx', pkg.to_stream.read, 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet')
i = add.('gel-qa.png', png, 'image/png')
File.write(Rails.root.join('tmp/obt-sheet-browser.json'), { email: U.email, password: PASSWORD, task: t.id, csv: c.id, xlsx: x.id, png: i.id }.to_json, perm: 0o600)
puts 'fixtures ready'
