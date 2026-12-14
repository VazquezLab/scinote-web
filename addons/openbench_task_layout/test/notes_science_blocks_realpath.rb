# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Science blocks, real path (plan-v35..v38), after notes_science_blocks_check.js left the disposable task's note holding one block of
# each kind (structure, timer, alignment, network): (a) the description STORED by Rails (core's sanitizer applied) keeps every block's
# exact mirror (div / p / pre with their classes, generated title, data); (b) it is written with the room's state to OUT for the node
# reseed check (notes_science_blocks_reseed.mjs); (c) NoteRenderer (fallback / version viewer) shows each block's title and data;
# (d) a core task copy carries the same description. Synthetic data only.
# Run: .trial/bin/app.sh bin/rails runner addons/openbench_task_layout/test/notes_science_blocks_realpath.rb <task id> <out dir under /usr/src/app>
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
flat = d.gsub(/>\s+</, '><')
%w(structure timer alignment network).each do |kind|
  re = %r{<div class="obt-block obt-block--#{kind}"><p class="obt-block__title">[^<]+</p><pre class="obt-block__data">[^<]*</pre></div>}
  check.("(a) stored description keeps the #{kind} block's exact mirror", flat.match?(re), flat[0, 300])
end
check.('(a) structure title', flat.include?('<p class="obt-block__title">Protein structure 1CRN (cartoon)</p>'))
check.('(a) structure data', flat.include?('{&quot;pdbId&quot;:&quot;1CRN&quot;,&quot;style&quot;:&quot;cartoon&quot;}') || flat.include?('{"pdbId":"1CRN","style":"cartoon"}'))
check.('(a) alignment FASTA kept', flat.include?('&gt;syn_alpha') || flat.include?('>syn_alpha'))
check.('(a) network payload kept', flat.include?('obt-network/1'))
doc = OpenbenchTaskLayout::NoteDoc.find_by(my_module_id: task.id)
File.write(File.join(out, 'description.html'), d)
File.binwrite(File.join(out, 'state.bin'), doc.ydoc)
adapter_prev = ActiveJob::Base.queue_adapter
ActiveJob::Base.queue_adapter = :test
copy = task.deep_clone_to_experiment(admin, task.experiment)
ActiveJob::Base.queue_adapter = adapter_prev
MyModules::CopyContentJob.perform_now(admin.id, task.id, copy.id, skip_activities: true) rescue failures << "copy job: #{$!.message}"
copy.reload
check.('(d) copy carries the same description', copy.description.to_s == d, copy.description.to_s[0, 200])
File.write(File.join(out, 'copy.html'), copy.description.to_s)
include Warden::Test::Helpers
Warden.test_mode!
sess = ActionDispatch::Integration::Session.new(Rails.application); sess.host! 'localhost'; login_as(admin, scope: :user)
sess.get "/modules/#{task.id}/protocols"
r = Nokogiri::HTML(sess.response.body).at_css('#obt-fallback')&.inner_html.to_s
check.('(c) task page renders', sess.response.status == 200, sess.response.status.to_s)
text = Nokogiri::HTML::DocumentFragment.parse(r).text
check.('(c) fallback shows the block titles', ['Protein structure 1CRN (cartoon)', 'Timer: Viewer timer', 'Sequence alignment', 'Network'].all? { |t| text.include?(t) }, text[0, 300])
check.('(c) fallback shows the data', text.include?('>syn_alpha') && text.include?('"pdbId":"1CRN"'), text[0, 300])
File.write(File.join(out, 'rendered.html'), r)
puts failures.empty? ? "OK science realpath task=#{task.id} copy=#{copy.id}" : "FAIL\n#{failures.join("\n")}"
$stdout.flush
exit!(failures.empty? ? 0 : 1)
