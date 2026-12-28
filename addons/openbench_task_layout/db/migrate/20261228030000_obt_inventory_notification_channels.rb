# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Owner 2026-12-28: low-stock and -80 C warnings ("repository_stock") in the app and by email; reminders (in use, take over, weekly
# check: new group "repository_reminders") in the app only. Every user gets these values: the previous migration (20261228020000)
# gave everyone the same placeholder a few hours earlier and no real user exists yet, so there is no personal choice to keep.
class ObtInventoryNotificationChannels < ActiveRecord::Migration[8.1]
  class Setting < ActiveRecord::Base
    self.table_name = 'user_settings'
  end

  def up
    Setting.where(key: 'notifications_settings').find_each do |setting|
      value = setting.value.is_a?(Hash) ? setting.value : {}
      setting.update_columns(value: value.merge('repository_stock' => { 'email' => true, 'in_app' => true },
                                                'repository_reminders' => value['repository_reminders'] || { 'email' => false, 'in_app' => true }))
    end
  end

  def down
    # the earlier placeholder had email off: nothing to restore safely
  end
end
