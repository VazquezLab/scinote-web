# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Dark mode: add the dark colors to the built CSS and theme.js to application_pack.js (script/build_dark.mjs), as part of
# assets:precompile, strictly after the javascript, css and tailwind builds (they are this task's prerequisites) and before
# Sprockets digests the files. The output is never committed.
# In development, run `rails obt:dark:rewrite` again after any manual build: the builds overwrite the dark code.
namespace :obt do
  namespace :dark do
    script = File.expand_path('../../script/build_dark.mjs', __dir__)

    desc 'Add dark mode colors to the CSS already in app/assets/builds'
    task :rewrite do
      sh 'node', script, Rails.root.join('app/assets/builds').to_s
    end

    task build: %w(javascript:build css:build tailwindcss:build) do
      Rake::Task['obt:dark:rewrite'].invoke
    end
  end
end

task 'assets:precompile' => 'obt:dark:build'
