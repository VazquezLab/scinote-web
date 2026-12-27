# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require 'openbench_task_layout/engine'

module OpenbenchTaskLayout
  BIGINT_MAX = (2**63) - 1
  # A Base62 token (mention, image) as a database id, or nil when it is not a positive PostgreSQL bigint: an over-long token pasted or
  # imported into Notes must never reach a query (ActiveModel::RangeError -> 500, and the sync server would retry its save for ever).
  def self.db_id(token)
    id = (Base62.decode(token.to_s) rescue nil)
    id if id.is_a?(Integer) && id.positive? && id <= BIGINT_MAX
  end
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
