# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Warnings of the inventory jobs (overdue lots at -80 C). Shown and mailed under the same personal setting as SciNote's own low-stock
  # reminder ("repository_stock": in the app and by email by default, owner 2026-12-28). Reminders (in use, weekly check) use
  # InventoryReminderNotification. params: title, message (HTML, already escaped), user_id.
  class InventoryNotification < ::BaseNotification
    def self.subtype = :item_low_stock_reminder

    # To the lab manager and the PI: everyone with the Owner role in the team.
    def self.to_owners(team, title:, message:)
      owners = ::UserAssignment.where(assignable: team, user_role: ::UserRole.find_predefined_owner_role).includes(:user).map(&:user)
      owners.each { |user| with(title: title, message: message).deliver_later(user) }
    end

    # To the given people only (in_use.rb: the Owner, or the lab manager).
    def self.to_users(users, title:, message:)
      users.compact.uniq.each { |user| with(title: title, message: message).deliver_later(user) }
    end

    def title = params[:title]
    def message = params[:message]
    def subject = nil
  end
end
