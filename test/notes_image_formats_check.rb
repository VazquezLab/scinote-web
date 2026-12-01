# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Notes images in formats browsers cannot show from the original upload (bugs-codex/notes-svg-attachments-show-broken-images.md):
# TIFF resolves to a PNG representation, SVG to the task-bound sanitized route ImagesController#svg (Rails serves the SVG blob as a download
# and blocks libvips' svgload; see svg_display_check.rb), browser-native formats (PNG) keep the original blob URL - in
# ImagesController#resolve and NoteRenderer alike.
# Run: .trial/bin/app.sh bin/rails runner addons/openbench_task_layout/test/notes_image_formats_check.rb
# Creates a disposable synthetic project (one task whose Notes hold an SVG, a TIFF and a PNG in a table cell and a list item, plus a
# tokenless image whose stored src is the SVG's blob URL, for the browser check), follows
# each resolved URL to the bytes the browser would get, and deletes everything afterwards. OBT_KEEP=1 keeps the task for a browser
# check and prints its id (delete it later with OBT_CLEANUP=<project id>). Any failed assertion => exit 1.
include Warden::Test::Helpers
Warden.test_mode!
ActionController::Base.allow_forgery_protection = false
ActiveRecord.query_transformers.delete(ActiveRecord::QueryLogs) if defined?(ActiveRecord::QueryLogs)
Rails.logger.level = Logger::WARN
ActiveRecord::Base.logger = nil

RESULTS = []
def check(label, ok, detail = nil)
  RESULTS << [label, ok ? true : false]
  puts "#{ok ? 'PASS' : 'FAIL'} #{label}#{detail ? "  (#{detail})" : ''}"
end

def cleanup(project)
  exp_ids = Experiment.where(project_id: project.id).pluck(:id)
  task_ids = MyModule.where(experiment_id: exp_ids).pluck(:id)
  OpenbenchTaskLayout::NoteDoc.where(my_module_id: task_ids).delete_all
  OpenbenchTaskLayout::NoteVersion.where(my_module_id: task_ids).delete_all
  TinyMceAsset.where(object_type: 'MyModule', object_id: task_ids).find_each(&:destroy)
  Activity.where(project_id: project.id).delete_all
  MyModule.where(id: task_ids).find_each(&:destroy!)   # Project#destroy does not cascade to experiments and tasks
  Experiment.where(id: exp_ids).find_each(&:destroy!)
  project.destroy!
  check 'cleanup: synthetic project, experiments and tasks removed', !Project.exists?(project.id) && !MyModule.exists?(id: task_ids)
end

def finish!
  failed = RESULTS.reject { |_, ok| ok }
  puts "SUMMARY: #{RESULTS.size - failed.size}/#{RESULTS.size} passed" + (failed.empty? ? '' : "  FAILED: #{failed.map(&:first).join(' | ')}")
  $stdout.flush
  exit!(failed.empty? && RESULTS.any? ? 0 : 1)
end

if (pid = ENV['OBT_CLEANUP'].presence)
  project = Project.find_by(id: pid)
  abort 'not a synthetic check project' unless project&.name&.start_with?('OBT QA Image Formats ')
  cleanup(project)
  finish!
end

SVG = %(<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24"><rect width="24" height="24" fill="#2a7"/></svg>)
PNG = Base64.decode64('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==')
TIFF = Vips::Image.black(16, 12).add(120).cast(:uchar).write_to_buffer('.tif')
in_thread = ->(&blk) { t = Thread.new(&blk); ActiveSupport::Dependencies.interlock.permit_concurrent_loads { t.value } }

admin = User.find_by!(email: 'admin@example.org')
team = admin.teams.first
admin.permission_team = team
project = nil
begin
  project = Project.create!(name: "OBT QA Image Formats #{Time.now.to_i}", team: team, created_by: admin)
  exp = Experiment.create!(name: 'OBT QA image formats', project: project, created_by: admin, last_modified_by: admin)
  task = MyModule.create!(name: 'OBT QA image formats', experiment: exp, created_by: admin, last_modified_by: admin, x: 0, y: 0)
  files = { svg: [SVG, 'qa-figure.svg', 'image/svg+xml'], tiff: [TIFF, 'qa-scan.tif', 'image/tiff'], png: [PNG, 'qa-gel.png', 'image/png'] }
  tok = files.transform_values do |(bytes, name, type)|
    asset = TinyMceAsset.create!(object: task, team: team, estimated_size: bytes.bytesize, saved: true)
    asset.image.attach(io: StringIO.new(bytes), filename: name, content_type: type)
    Base62.encode(asset.id)
  end
  other = MyModule.create!(name: 'OBT QA image formats other', experiment: exp, created_by: admin, last_modified_by: admin, x: 50, y: 50)
  foreign = TinyMceAsset.create!(object: other, team: team, estimated_size: PNG.bytesize, saved: true)
  foreign.image.attach(io: StringIO.new(PNG), filename: 'qa-other.png', content_type: 'image/png')
  foreign_token = Base62.encode(foreign.id)
  img = ->(k) { %(<img data-mce-token="#{tok[k]}" alt="#{k} figure" width="24" height="24">) }
  svg_blob = TinyMceAsset.find(Base62.decode(tok[:svg])).image
  stored = Rails.application.routes.url_helpers.rails_blob_path(svg_blob, disposition: 'inline', only_path: true)
  OpenbenchTaskLayout.with_note_writer do
    task.update!(description: %(<p>QA image formats</p><table><tbody><tr><td>#{img.(:svg)}</td><td>#{img.(:tiff)}</td></tr></tbody></table>) +
                              %(<ul><li>#{img.(:svg)}</li><li>#{img.(:png)}</li></ul><p><img src="#{stored}" alt="stored svg"></p>))
  end

  # what the editor gets: POST images/resolve as a signed-in team member
  resolved = in_thread.call do
    s = ActionDispatch::Integration::Session.new(Rails.application); s.host! 'localhost'
    login_as(admin, scope: :user)
    s.post '/obt/images/resolve', params: { task_id: task.id, tokens: tok.values + [foreign_token] }, as: :json
    check 'images/resolve -> 200', s.response.status == 200, "HTTP #{s.response.status}"
    JSON.parse(s.response.body)['images']
  end
  # what the browser gets for each URL: follow the redirects to the served bytes
  fetch = lambda do |path|
    in_thread.call do
      s = ActionDispatch::Integration::Session.new(Rails.application); s.host! 'localhost'
      login_as(admin, scope: :user)
      6.times do
        s.get path
        break unless s.response.redirect?

        path = s.response.location
      end
      r = s.response
      { status: r.status, type: r.media_type, disposition: r.headers['Content-Disposition'].to_s.split(';').first,
        size: (Vips::Image.new_from_buffer(r.body, '').then { |i| [i.width, i.height] } rescue nil), magic: r.body.b[0, 8] }
    end
  end
  served = tok.to_h { |k, t| [k, fetch.(resolved[t])] }
  served.each { |k, v| puts "  #{k}: #{resolved[tok[k]]} -> #{v.except(:magic).inspect}" }
  png_magic = "\x89PNG\r\n\x1A\n".b
  svg_route = Rails.application.routes.url_helpers.obt_image_svg_path(task_id: task.id, token: tok[:svg])
  check 'svg: resolves to the sanitized task-bound route, served inline as image/svg+xml',
        resolved[tok[:svg]] == svg_route && served[:svg][:status] == 200 && served[:svg][:type] == 'image/svg+xml' &&
        served[:svg][:disposition] == 'inline', "#{resolved[tok[:svg]].inspect} #{served[:svg].except(:magic).inspect}"
  check 'tiff: resolved URL serves a PNG image the browser can show inline (representation, 16x12)',
        resolved[tok[:tiff]].include?('/representations/') && served[:tiff][:status] == 200 && served[:tiff][:type] == 'image/png' &&
        served[:tiff][:magic] == png_magic && served[:tiff][:disposition] == 'inline' && served[:tiff][:size] == [16, 12],
        served[:tiff].except(:magic).inspect
  check "another task's image token resolves to null", resolved.key?(foreign_token) && resolved[foreign_token].nil?, resolved[foreign_token].inspect
  check 'png: still the original blob (no variant)', resolved[tok[:png]].include?('/blobs/') && served[:png][:type] == 'image/png' &&
                                                     served[:png][:size] == [1, 1], resolved[tok[:png]]

  # the server-rendered read-only view / version viewer
  view = ApplicationController.new.view_context
  html = OpenbenchTaskLayout::NoteRenderer.render(task.description, task, view)
  rendered = Nokogiri::HTML::DocumentFragment.parse(html)
  srcs = rendered.css('img').to_h { |i| [i['alt'], i['src']] }
  boxes = rendered.css('span.obt-img--missing').map(&:text)
  check 'NoteRenderer: svg/tiff/png use the same paths as the resolver; only the tokenless stored svg is a text box',
        srcs == { 'svg figure' => svg_route, 'tiff figure' => resolved[tok[:tiff]], 'png figure' => resolved[tok[:png]] } &&
        rendered.css('img[alt="svg figure"]').size == 2 && boxes == ['Image unavailable'] &&
        !html.include?(stored), "imgs #{srcs.inspect}, boxes #{boxes.inspect}"

  frag = Nokogiri::HTML::DocumentFragment.parse(
    OpenbenchTaskLayout::NoteRenderer.render(%(<p><img data-mce-token="#{foreign_token}" alt="foreign" width="24" height="24"></p>), task, view)
  )
  box = frag.at_css('span.obt-img--missing')
  check 'NoteRenderer: an unresolvable image becomes a text box "Image unavailable", no <img>, no URL',
        box&.text == 'Image unavailable' && frag.css('img').empty? && !frag.to_html.include?('/rails/'), frag.to_html

  # a preserved earlier version with the same images, for the browser check's version viewer (normally created on the first save)
  OpenbenchTaskLayout::NoteVersion.create!(my_module: task, kind: 'original_html', content: task.description, created_at: Time.current)

  if ENV['OBT_KEEP'] == '1'
    puts "KEPT: project #{project.id}, task #{task.id} (/modules/#{task.id}/protocols); tokens #{tok.inspect}"
    project = nil
  end
ensure
  cleanup(project) if project
end
finish!
