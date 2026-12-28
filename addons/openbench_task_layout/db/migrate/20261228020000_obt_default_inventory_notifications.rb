# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Inventory notices (low stock, -80 C overdue lots, weekly check, in-use reminders) use SciNote's "repository stock" notification
# setting, which core never sets: such notices were saved but hidden in the app and not mailed, for every user. Give every user
# who never chose it the same default new users now get (lib/openbench_task_layout/engine.rb): shown in the app, email off.
# A user who already set it keeps their choice.
class ObtDefaultInventoryNotifications < ActiveRecord::Migration[8.1]
  class Setting < ActiveRecord::Base
    self.table_name = 'user_settings'
  end

  def up
    Setting.where(key: 'notifications_settings').find_each do |setting|
      value = setting.value.is_a?(Hash) ? setting.value : {}
      next if value.key?('repository_stock')

      setting.update_columns(value: value.merge('repository_stock' => { 'email' => false, 'in_app' => true }))
    end
  end

  def down
    # nothing to undo safely: a user may have chosen the same value since
  end
end
