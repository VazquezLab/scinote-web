# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Reminders of the inventory: "are you still using ...?" and its escalation, take-over notices and the weekly check. Their own
  # notification group, "repository_reminders" (engine.rb): shown in the app, not mailed by default (owner 2026-12-28: no email for
  # open bottles). params: title, message (HTML, already escaped).
  class InventoryReminderNotification < InventoryNotification
    def self.subtype = :obt_inventory_reminder
  end
end
