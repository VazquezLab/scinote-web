# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Render gate, step 2/3 (read-only; no writes): render each fixture's source AND our mirror exactly as SciNote displays a task
# description: sanitize_input (as stored) -> TinyMceAsset.generate_url -> custom_auto_link (smart annotations, images).
ActiveRecord.query_transformers.delete(ActiveRecord::QueryLogs) if defined?(ActiveRecord::QueryLogs)
ActiveRecord::Base.logger = nil
dir = File.expand_path('../sync/test/out', __dir__)
input = JSON.parse(File.read(File.join(dir, 'gate_in.json')))
task = MyModule.find_by(id: 3) or abort('needs the example task 3: run on the dev database or a clone of it')
admin = User.find_by!(email: 'admin@example.org')
ctrl = ApplicationController.new
ctrl.request = ActionDispatch::TestRequest.create
ctrl.define_singleton_method(:current_user) { admin }
ctrl.define_singleton_method(:current_team) { task.team }
h = ctrl.view_context
h.define_singleton_method(:current_user) { admin }
h.define_singleton_method(:current_team) { task.team }
render = lambda do |html|
  stored = h.sanitize_input(html).to_str
  h.custom_auto_link(TinyMceAsset.generate_url(stored, task), simple_format: false, tags: %w(img), team: task.team).to_str
end
out = input.transform_values { |v| { 'source' => render.call(v['source']), 'mirror' => render.call(v['mirror']) } }
File.write(File.join(dir, 'gate_rendered.json'), JSON.generate(out))
puts "rendered #{out.size} fixtures"
