# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require 'openbench_task_layout/engine'

module OpenbenchTaskLayout
  # Source of vendor/assets/obt/password-toggle.js, inlined into the layouts (see app/overrides/layouts/password_toggle.rb).
  # Read once, except in development, where edits apply on the next page load.
  def self.password_toggle_js
    return read_password_toggle_js if Rails.env.development?

    @password_toggle_js ||= read_password_toggle_js
  end

  def self.read_password_toggle_js
    Engine.root.join('vendor/assets/obt/password-toggle.js').read.freeze
  end
  private_class_method :read_password_toggle_js
end
