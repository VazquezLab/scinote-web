# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Real-path step 2 (plan-v34 / v22 1.10), after notes_toolbar_v23_realpath.js saved the phase-1 note through the live editor:
# (a) the stored description (core sanitize_input on the Rails store) keeps the class-based callouts with their generated labels, the
# plate's header cells, sub/sup, the python code block; (b) it is written with the room's state to OUT for the node reseed check
# (notes_toolbar_v23_reseed.mjs: lossless + same document as the stored Yjs state); (c) NoteRenderer (fallback / version viewer)
# shows the callouts with "Critical point" / "Pause point"; (d) a core task copy (deep_clone_to_experiment + CopyContentJob) carries the
# same description; (e) core's report partial text includes the callout labels.
# Run: .trial/bin/app.sh bin/rails runner addons/openbench_task_layout/test/notes_toolbar_v23_realpath.rb <task id> <out dir under /usr/src/app>
Rails.logger.level = Logger::WARN
ActionController::Base.allow_forgery_protection = false
ActiveRecord.query_transformers.delete(ActiveRecord::QueryLogs) if defined?(ActiveRecord::QueryLogs)
ActiveRecord::Base.logger = nil
admin = User.find_by!(email: 'admin@example.org')
task = MyModule.find(ARGV[0])
abort 'not a synthetic task' unless task.experiment.project.name.start_with?('OBT QA Toolbar ')
out = ARGV[1]
failures = []
check = ->(name, cond, detail = '') { failures << "#{name} #{detail}" unless cond }
d = task.description.to_s
%w(<div\ class="obt-callout\ obt-callout--critical"><p\ class="obt-callout__label">Critical\ point</p><p\ class="obt-callout__summary">RNA\ work</p>
   <div\ class="obt-callout\ obt-callout--pause"><p\ class="obt-callout__label">Pause\ point</p>
   <th <sub>2</sub> <sup>6</sup> language-python task-list-item\ checked [@user~a1B]).each do |frag|
  # (core re-serializes a description that holds task images as a whole document with line breaks between blocks: compare without them)
  check.("(a) stored description keeps #{frag[0, 60]}", d.gsub(/>\s+</, '><').include?(frag), d[0, 400])
end
doc = OpenbenchTaskLayout::NoteDoc.find_by(my_module_id: task.id)
File.write(File.join(out, 'description.html'), d)
File.binwrite(File.join(out, 'state.bin'), doc.ydoc)
adapter_prev = ActiveJob::Base.queue_adapter
ActiveJob::Base.queue_adapter = :test
copy = task.deep_clone_to_experiment(admin, task.experiment)
ActiveJob::Base.queue_adapter = adapter_prev
MyModules::CopyContentJob.perform_now(admin.id, task.id, copy.id, skip_activities: true) rescue failures << "copy job: #{$!.message}"
copy.reload
check.('(d) copy carries the same description (image token re-pointed)', copy.description.to_s.gsub(/data-mce-token="[0-9a-zA-Z]+"/, 'T') == d.gsub(/data-mce-token="[0-9a-zA-Z]+"/, 'T'), copy.description.to_s[0, 200])
File.write(File.join(out, 'copy.html'), copy.description.to_s)
# (c) the REAL fallback: the task page as the admin sees it (NoteRenderer output inside #obt-fallback, mentions rendered by core)
include Warden::Test::Helpers
Warden.test_mode!
sess = ActionDispatch::Integration::Session.new(Rails.application); sess.host! 'localhost'; login_as(admin, scope: :user)
sess.get "/modules/#{task.id}/protocols"
r = Nokogiri::HTML(sess.response.body).at_css('#obt-fallback')&.inner_html.to_s
check.('(c) task page renders', sess.response.status == 200, sess.response.status.to_s)
check.('(c) renderer: critical label', r.include?('obt-callout__label">Critical point'), r[0, 300])
check.('(c) renderer: pause label', r.include?('Pause point'))
File.write(File.join(out, 'rendered.html'), r)
text = Nokogiri::HTML::DocumentFragment.parse(r).text
check.('(c) fallback text names the kinds', text.include?('Critical point') && text.include?('Pause point') && text.include?('Keep on ice'))
# (e) core's HTML report partial for the task (reports/elements/_my_module_element, as a report renders it; view context as in
# test/render_gate.rb)
ctrl = ApplicationController.new
ctrl.request = ActionDispatch::TestRequest.create
ctrl.define_singleton_method(:current_user) { admin }
ctrl.define_singleton_method(:current_team) { task.team }
h = ctrl.view_context
h.define_singleton_method(:current_user) { admin }
h.define_singleton_method(:current_team) { task.team }
h.instance_variable_set(:@settings, Report::DEFAULT_SETTINGS.deep_stringify_keys)
rep_html = begin
  h.render(partial: 'reports/elements/my_module_element', locals: { my_module: task.reload, export_all: false })
rescue StandardError => e
  failures << "(e) report partial render failed: #{e.class}: #{e.message.lines.first}"
  ''
end
rep = Nokogiri::HTML::DocumentFragment.parse(rep_html.to_s).text
File.write(File.join(out, 'report.html'), rep_html.to_s)
check.('(e) core report names the kinds', rep.include?('Critical point') && rep.include?('Pause point') && rep.include?('RNA work') && rep.include?('Keep on ice'), rep[0, 300])
# (f) a shareable link of the task (core's own page for anonymous readers) shows the callouts with their labels
# (created as core's controller does; the create route is gated by a team setting that is off here)
link = task.reload.shareable_link || task.create_shareable_link(uuid: task.signed_id(expires_in: 1.hour), description: 'synthetic check', team: task.team, created_by: admin)
if link
  anon = ActionDispatch::Integration::Session.new(Rails.application); anon.host! 'localhost'
  anon.get "/shared/#{link.uuid}/protocol"
  shared = Nokogiri::HTML(anon.response.body).text
  check.('(f) shareable link shows the kinds', anon.response.status == 200 && shared.include?('Critical point') && shared.include?('Pause point'), "#{anon.response.status} #{shared[0, 120]}")
  link.destroy
else
  failures << "(f) shareable link not created (#{sess.response.status})"
end
puts failures.empty? ? "OK realpath task=#{task.id} copy=#{copy.id}" : "FAIL\n#{failures.join("\n")}"
$stdout.flush
exit!(failures.empty? ? 0 : 1)
