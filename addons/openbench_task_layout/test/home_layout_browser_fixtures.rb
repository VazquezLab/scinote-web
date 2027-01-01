# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Synthetic data for home_layout_browser_check.js: low-stock items with long names in an inventory with a long name (so the Lab cards
# have rows that must wrap), equipment booking on (all six Lab cards), no saved layouts. Run through .trial/bin/guards-browser.sh
# (disposable copy). Writes sign-in data to tmp/obt-home-layout.json (mode 0600).
load File.expand_path('inventory_helpers.rb', __dir__)
ENV.delete('OBT_LAB_MANAGER_EMAIL')
ENV.delete('OBT_PI_USER_IDS')
settings = ApplicationSettings.instance
settings.update!(values: settings.values.merge('equipment_booking_enabled' => true))
inv = inventory
inv.repo.update!(name: "QA layout inventory with a deliberately long name for wrapping checks #{RUN}")
6.times do |i|
  row = item(inv, 1, name: "QA layout item #{i + 1} Supercalifragilistic reagent kit with an unusually long product name")
  RepositoryRow.find(row.id).repository_stock_value.update!(low_stock_threshold: 3)
  OpenbenchTaskLayout::Monitoring.set!(row, true, U)
end
UserSetting.where(key: OpenbenchTaskLayout::HomeLayout::KEYS.values).delete_all
UserSetting.where(user_id: U.id, key: "theme").delete_all # follow the system theme (the check sets light or dark)
File.write(Rails.root.join('tmp/obt-home-layout.json'), { email: U.email, password: PASSWORD, user: U.id }.to_json, perm: 0o600)
puts 'fixtures ready'
