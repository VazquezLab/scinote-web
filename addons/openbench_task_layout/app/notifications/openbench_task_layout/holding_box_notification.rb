# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Mail-in box reminders (days 1, 3, 5, 6, 7; holding_box.rb). Their own group "repository_holding_box", in the app and by e-mail by
  # default (owner 2026-12-29); each person can still switch either off in their notification settings. params: title, message.
  class HoldingBoxNotification < InventoryNotification
    def self.subtype = :obt_holding_box
  end
end
