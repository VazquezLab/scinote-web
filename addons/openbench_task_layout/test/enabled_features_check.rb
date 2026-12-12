# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Enabled SciNote features (migration 20261212120000_obt_enable_features.rb, label_preview.rb, SCINOTE_OVE_ENABLED in the env).
# Run: .trial/bin/app.sh bin/rails runner addons/openbench_task_layout/test/enabled_features_check.rb
#      production kit: deploy/bin/scinote-run.sh exec bin/rails runner addons/openbench_task_layout/test/enabled_features_check.rb
# OBT_EXPECT_OFF=forms_enabled[,...]: those keys must be exactly false (an operator's opt-out); every other key exactly true.
# Read-only. Any failed assertion => exit 1.
ActiveRecord::Base.logger = nil

RESULTS = []
def check(label, ok, detail = nil)
  ok = ok ? true : false # Module#< and friends may return nil
  RESULTS << ok
  puts "#{ok ? 'PASS' : 'FAIL'} #{label}#{detail ? "  (#{detail})" : ''}"
end

migration_file = Dir[OpenbenchTaskLayout::Engine.root.join('db/migrate/*_obt_enable_features.rb')].first
version = File.basename(migration_file).split('_').first
require migration_file
FLAGS = ObtEnableFeatures::FLAGS.keys

# effective gates core consults (methods must exist: a rename upstream fails here)
GATES = {
  'user_groups_enabled' => -> { UserGroup.enabled? },
  'label_templates_enabled' => -> { LabelTemplate.enabled? },
  'forms_enabled' => -> { Form.forms_enabled? },
  'equipment_booking_enabled' => -> { Repository.equipment_booking_enabled? },
  'stock_management_enabled' => -> { RepositoryBase.stock_management_enabled? },
  'repository_row_connections_enabled' => -> { RepositoryBase.repository_row_connections_enabled? },
  'storage_locations_enabled' => -> { StorageLocation.storage_locations_enabled? },
  'versioned_attachments_enabled' => -> { VersionedAttachments.enabled? },
  'protocol_content_locking_enabled' => -> { Protocol.content_locking_enabled? }
}.freeze
check('every migration flag has a gate here', GATES.keys.sort == FLAGS.sort, (FLAGS - GATES.keys).join(',').presence)

expect_off = ENV.fetch('OBT_EXPECT_OFF', '').split(',').map(&:strip).reject(&:empty?)
check('OBT_EXPECT_OFF names only known flags', (expect_off - FLAGS).empty?, (expect_off - FLAGS).join(',').presence)

conn = ActiveRecord::Base.connection
check('migration applied', conn.select_value("SELECT 1 FROM schema_migrations WHERE version = #{conn.quote(version)}").present?, version)
check('settings.id has a sequence default', conn.select_value(<<~SQL.squish).to_s.include?('nextval'))
  SELECT column_default FROM information_schema.columns WHERE table_name = 'settings' AND column_name = 'id'
SQL
check('settings.type has a unique index', conn.select_value(<<~SQL.squish).present?)
  SELECT 1 FROM pg_indexes WHERE tablename = 'settings' AND indexdef ILIKE 'CREATE UNIQUE INDEX%(type)%'
SQL
rows = conn.select_values("SELECT \"values\"::text FROM settings WHERE type = 'ApplicationSettings'")
check('exactly one ApplicationSettings row', rows.size == 1, "#{rows.size} rows")
stored = rows.size == 1 ? JSON.parse(rows.first) : {}
check('ApplicationSettings values is a JSON object', stored.is_a?(Hash))
stored = {} unless stored.is_a?(Hash)

FLAGS.each do |key|
  want = !expect_off.include?(key)
  state = if !stored.key?(key) then 'missing'
          elsif stored[key] == true then 'true'
          elsif stored[key] == false then 'explicit false'
          else "invalid #{stored[key].inspect}"
          end
  effective = GATES[key]&.call
  check("#{key}: stored #{state}, effective #{effective.inspect}, expected #{want}",
        stored[key].equal?(want) && (effective ? true : false) == want)
end

check('SCINOTE_OVE_ENABLED=true in this process', ENV['SCINOTE_OVE_ENABLED'] == 'true')
check('OpenVectorEditorService.enabled?', (OpenVectorEditorService.enabled? rescue false))

# label preview: without LABEL_PREVIEW_URL, the local placeholder image and no AWS client
check('core still defines the Lambda preview method',
      LabelTemplatesPreviewService.private_instance_methods(false).include?(OpenbenchTaskLayout::LabelPreview::METHOD))
check('label preview guard installed', LabelTemplatesPreviewService < OpenbenchTaskLayout::LabelPreview::Hook)
old_url = ENV.delete('LABEL_PREVIEW_URL')
begin
  aws_built = false
  lambda_class = defined?(Aws::Lambda::Client) ? Aws::Lambda::Client : nil
  lambda_class&.singleton_class&.prepend(Module.new { define_method(:new) { |*a, **k| aws_built = true; super(*a, **k) } })
  svc = LabelTemplatesPreviewService.new({ zpl: '^XA^FO20,20^FDTest^FS^XZ', width: 50, height: 25, density: 12 }, nil)
  payload = svc.generate_zpl_preview!.split.last
  check('preview without LABEL_PREVIEW_URL returns the local placeholder PNG',
        svc.error.blank? && payload == OpenbenchTaskLayout::LabelPreview::IMAGE_BASE64 &&
          payload.unpack1('m0').start_with?("\x89PNG".b), svc.error)
  check('no AWS Lambda client built', !aws_built)
  # a configured renderer is still used: a loopback stub records the request and answers once with 200, once with 500
  require 'socket'
  server = TCPServer.new('127.0.0.1', 0)
  seen = []
  replies = [[200, 'U1RVQg=='], [500, 'renderer says no']]
  stub = Thread.new do
    replies.each do |code, body|
      client = server.accept
      head = +''
      head << client.gets.to_s until head.end_with?("\r\n\r\n")
      len = head[/content-length: *(\d+)/i, 1].to_i
      seen << [head.lines.first.strip, client.read(len)]
      client.write("HTTP/1.1 #{code} X\r\nContent-Type: text/plain\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}")
      client.close
    end
  end
  ENV['LABEL_PREVIEW_URL'] = "http://127.0.0.1:#{server.addr[1]}/zpl"
  ok_svc = LabelTemplatesPreviewService.new({ zpl: '^XA^FDstub^FS^XZ', width: 50, height: 25, density: 12 }, nil)
  ok_payload = ok_svc.generate_zpl_preview!.to_s.split.last
  err_svc = LabelTemplatesPreviewService.new({ zpl: '^XA^XZ', width: 50, height: 25, density: 12 }, nil)
  err_svc.generate_zpl_preview!
  stub.join(5)
  server.close
  check('with LABEL_PREVIEW_URL set, the renderer receives the POST with the ZPL',
        seen.size == 2 && seen[0][0].start_with?('POST /zpl') && seen[0][1].to_s.include?('^FDstub^FS'), seen.map(&:first).join(' | '))
  check('renderer success is passed through (not the placeholder)', ok_svc.error.blank? && ok_payload == 'U1RVQg==', ok_payload)
  check("renderer error keeps core's behaviour (error set, no placeholder)",
        err_svc.error == 'renderer says no' && err_svc.preview != OpenbenchTaskLayout::LabelPreview::IMAGE_BASE64, err_svc.error)
  check('still no AWS Lambda client built', !aws_built)
  ENV.delete('LABEL_PREVIEW_URL')
ensure
  ENV['LABEL_PREVIEW_URL'] = old_url if old_url
end

# core's db/structure.sql must never record an add-on migration (a fresh install would skip it)
structure = Rails.root.join('db/structure.sql').read
leaked = Dir[OpenbenchTaskLayout::Engine.root.join('db/migrate/*.rb')].map { |f| File.basename(f).split('_').first }
                                                                   .select { |v| structure.include?("'#{v}'") }
check('db/structure.sql lists no add-on migration version', leaked.empty?, leaked.join(',').presence)

failed = RESULTS.count(false)
puts "#{RESULTS.size - failed}/#{RESULTS.size} passed"
exit(failed.zero? ? 0 : 1)
