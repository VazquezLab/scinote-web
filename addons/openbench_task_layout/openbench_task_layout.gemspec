# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

Gem::Specification.new do |s|
  s.name        = 'openbench_task_layout'
  s.version     = '0.1.0'
  s.summary     = 'Task page: Notes and Protocol side by side'
  s.description = 'SciNote add-on (Rails engine) that lays out the task Notes and Protocol in two columns.'
  s.authors     = ['OpenBench']
  s.license     = 'MPL-2.0'
  s.files       = Dir['{app,lib,db,vendor}/**/*', 'README.md']
  s.require_paths = ['lib']
  s.required_ruby_version = '>= 3.4'

  # Markdown parser of the template import (lib/openbench_task_layout/protocol_import/markdown.rb). 0.23.x has another API.
  s.add_dependency 'commonmarker', '~> 2.0'
end
