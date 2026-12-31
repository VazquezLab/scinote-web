# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Invented items, locations and a drawn "room" picture for floor_map_browser_check.js. Run through .trial/bin/guards-browser.sh
# (disposable copy only). Writes sign-in data to tmp/obt-floor-map.json (mode 0600) and the picture to tmp/obt-floor-map.png.
load File.expand_path('inventory_helpers.rb', __dir__)
load File.expand_path('find_fixtures.rb', __dir__)
OpenbenchTaskLayout::FloorPlan.of_team(TEAM).destroy_all
F = find_fixtures
freezer = StorageLocation.create!(name: '[blue] Freezer QA', team: TEAM, created_by: U, metadata: {})
box = StorageLocation.create!(name: 'Box QA', team: TEAM, created_by: U, parent: freezer, container: true,
                              metadata: { display_type: 'grid', dimensions: [5, 5] })
StorageLocation.create!(name: '[red] Drawer QA III.I', team: TEAM, created_by: U, metadata: {})
StorageLocationRepositoryRow.create!(storage_location: box, repository_row: F.rows['PBS 10x'], created_by: U, metadata: { position: [2, 3] })
picture = Vips::Image.black(900, 600).add(245).cast(:uchar)
[[40, 40, 250, 140], [600, 60, 260, 120], [200, 380, 500, 160]].each do |x, y, w, h|
  picture = picture.draw_rect(150, x, y, w, h, fill: false)
end
picture.write_to_file(Rails.root.join('tmp/obt-floor-map.png').to_s)
File.write(Rails.root.join('tmp/obt-floor-map.json'),
           { email: U.email, password: PASSWORD, freezer: freezer.id, box: box.id, inventories: [F.supplies.repo.id, F.antibodies.repo.id],
             picture: Rails.root.join('tmp/obt-floor-map.png').to_s }.to_json, perm: 0o600)
puts 'fixtures ready'
