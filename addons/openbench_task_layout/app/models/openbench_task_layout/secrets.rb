# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Two independent credentials: OBT_TICKET_SECRET (Rails signs browser tickets, the sync server verifies them) and
  # OBT_INTERNAL_SECRET (the sync server calls Rails' /obt/internal/* storage + authz API). Refuse anything weak or shared.
  module Secrets
    MIN_LEN = 64

    module_function

    def ticket = fetch!('OBT_TICKET_SECRET')
    def internal = fetch!('OBT_INTERNAL_SECRET')

    def validate!
      raise ArgumentError, 'OBT_TICKET_SECRET and OBT_INTERNAL_SECRET must differ' if ticket == internal

      true
    end

    def fetch!(name)
      value = ENV[name].to_s
      raise ArgumentError, "#{name} must be a generated hex secret of at least #{MIN_LEN} characters" unless value.match?(/\A\h{#{MIN_LEN},}\z/)

      value
    end
  end
end
