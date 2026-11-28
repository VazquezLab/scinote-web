# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require 'openssl'
require 'base64'

module OpenbenchTaskLayout
  # Short-lived HMAC-signed ticket the browser presents to the sync server: "body.signature". Carries no personal data.
  module Ticket
    TTL = 5.minutes

    module_function

    def sign(my_module_id:, user_id:, can_edit:)
      payload = { t: my_module_id, u: user_id, e: can_edit ? true : false, x: TTL.from_now.to_i }
      body = Base64.urlsafe_encode64(payload.to_json, padding: false)
      "#{body}.#{OpenSSL::HMAC.hexdigest('SHA256', Secrets.ticket, body)}"
    end
  end
end
