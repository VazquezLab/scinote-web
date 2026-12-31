# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Floor plan (GET /obt/map; floor_map_controller.rb, find/floor_map.rb) through the running app: picture validation, one target per
# rectangle and per target one rectangle, permissions, the default-view redirect, cascades, hidden targets, the picture endpoint,
# colours and "Show on map". Run through .trial/bin/guards.sh (disposable copies only), synthetic records.
load File.expand_path('inventory_helpers.rb', __dir__)
P = OpenbenchTaskLayout::FloorPlan
M = OpenbenchTaskLayout::FloorMarker
P.of_team(TEAM).destroy_all

def png(width = 400, height = 300)
  path = Rails.root.join('tmp', "obt-plan-#{SecureRandom.hex(4)}.png").to_s
  Vips::Image.black(width, height).add(220).cast(:uchar).write_to_file(path)
  File.binread(path)
ensure
  File.delete(path) if path && File.exist?(path)
end

# one multipart POST as this signed-in client (Client only does urlencoded and JSON)
def upload(client, url, fields, file = nil, filename: 'room.png', type: 'image/png')
  boundary = "obt#{SecureRandom.hex(8)}"
  token = client.instance_variable_get(:@token)
  body = ''.b
  fields.merge('authenticity_token' => token).each do |k, v|
    body << "--#{boundary}\r\nContent-Disposition: form-data; name=\"#{k}\"\r\n\r\n#{v}\r\n".b
  end
  if file
    body << "--#{boundary}\r\nContent-Disposition: form-data; name=\"image\"; filename=\"#{filename}\"\r\nContent-Type: #{type}\r\n\r\n".b << file.b << "\r\n".b
  end
  body << "--#{boundary}--\r\n".b
  req = Net::HTTP::Post.new(url)
  req['Cookie'] = client.instance_variable_get(:@cookies).map { |k, v| "#{k}=#{v}" }.join('; ')
  req['Content-Type'] = "multipart/form-data; boundary=#{boundary}"
  req['Accept'] = 'text/html'
  req.body = body
  res = Net::HTTP.start(BASE.host, BASE.port) { |http| http.request(req) }
  client.instance_variable_get(:@mutex).synchronize { Array(res.get_fields('Set-Cookie')).each { |c| n, v = c.split(';').first.split('=', 2); client.instance_variable_get(:@cookies)[n] = v } }
  res
end

def page(client, url)
  res = client.call(:get, url, form: true)
  [res, Nokogiri::HTML(res.body.to_s.force_encoding('UTF-8'))]
end
def form(client, verb, url, params = {}) = client.call(verb, url, params.merge('authenticity_token' => client.instance_variable_get(:@token)), form: true)
def mark(plan, params) = form(WEB, :post, '/obt/map/markers', { plan: plan.id, x: 10, y: 10, w: 20, h: 15 }.merge(params))

VIEWER = member('Viewer', role: UserRole.find_predefined_viewer_role)
NORMAL = member('Normal')
VIEW = Client.new.sign_in(VIEWER.email, PASSWORD)
NORM = Client.new.sign_in(NORMAL.email, PASSWORD)
def can_create?(user) = TEAM.permission_granted?(user, TeamPermissions::STORAGE_LOCATIONS_CREATE)

freezer = StorageLocation.create!(name: "[blue] Freezer #{RUN}", team: TEAM, created_by: U, metadata: {})
rack = StorageLocation.create!(name: uniq('Rack'), team: TEAM, created_by: U, parent: freezer, metadata: {})
box = StorageLocation.create!(name: uniq('Box'), team: TEAM, created_by: U, parent: rack, container: true,
                              metadata: { display_type: 'grid', dimensions: [5, 5] })
drawer = StorageLocation.create!(name: "[red] Drawer III.I #{RUN}", team: TEAM, created_by: U, metadata: {})
EQUIPMENT = inventory.tap { |i| i.repo.update!(name: uniq('Equipment')) }
centrifuge = item(EQUIPMENT, nil, name: uniq('Centrifuge'))
buffer = item(EQUIPMENT, nil, name: uniq('Buffer bottle'))
StorageLocationRepositoryRow.create!(storage_location: box, repository_row: buffer, created_by: U, metadata: { position: [1, 1] })

section '1. Redirect: off without a plan' do
  res, = page(WEB, '/storage_locations')
  check 'the Locations page is the table while there is no plan', res.code == '200', res.code
  res, doc = page(WEB, '/obt/map')
  check 'the map opens and says so', res.code == '200' && doc.text.include?('No floor plan yet'), res.code
end

section '2. Pictures' do
  before = P.of_team(TEAM).count
  upload(WEB, '/obt/map/plans', { 'name' => 'SVG room' }, '<svg xmlns="http://www.w3.org/2000/svg"><script/></svg>', filename: 'room.png')
  upload(WEB, '/obt/map/plans', { 'name' => 'Text room' }, 'not a picture')
  upload(WEB, '/obt/map/plans', { 'name' => 'Broken room' }, png.byteslice(0, 60))
  upload(WEB, '/obt/map/plans', { 'name' => 'No picture' })
  check 'SVG, text, truncated and missing pictures are refused', P.of_team(TEAM).count == before, P.of_team(TEAM).pluck(:name)
  res = upload(WEB, '/obt/map/plans', { 'name' => 'Huge room' }, "\x89PNG\r\n\x1a\n".b + ("0".b * (11 * 1024 * 1024)))
  check 'over 10 MB is cut off by the body limit', res.code == '413', res.code
  res = upload(WEB, '/obt/map/plans', { 'name' => 'Main lab' }, png)
  check 'a PNG is accepted', res.code == '302' && P.of_team(TEAM).one?, [res.code, P.of_team(TEAM).pluck(:name)]
end
PLAN = P.of_team(TEAM).first

section '3. Picture endpoint' do
  res = WEB.call(:get, "/obt/map/plans/#{PLAN.id}/image", form: true)
  check 'served with type, nosniff and private caching',
        res.code == '200' && res['content-type'] == 'image/png' && res['x-content-type-options'] == 'nosniff' && res['cache-control'].include?('private'),
        [res.code, res['content-type'], res['cache-control']]
  res = Client.new.call(:get, "/obt/map/plans/#{PLAN.id}/image", form: true)
  check 'signed out: refused', res.code == '302' || res.code == '401', res.code
  other = Team.create!(name: uniq('Team'), created_by: U)
  outsider = member('Outsider', team: other)
  res = Client.new.sign_in(outsider.email, PASSWORD).call(:get, "/obt/map/plans/#{PLAN.id}/image", form: true)
  check 'another team: not found', %w(403 404).include?(res.code), res.code
end

section '4. Rectangles: one target, one rectangle per target, inside the picture' do
  mark(PLAN, location: freezer.id)
  check 'a location is marked', M.exists?(storage_location_id: freezer.id)
  mark(PLAN, location: freezer.id, x: 50)
  check 'not twice', M.where(storage_location_id: freezer.id).count == 1
  mark(PLAN, equipment: "IT#{centrifuge.id}", x: 40, color: 'green')
  check 'an equipment item is marked by its ID', M.exists?(repository_row_id: centrifuge.id, color: 'green')
  count = M.count
  mark(PLAN, {})
  mark(PLAN, location: drawer.id, x: 90, w: 20)
  mark(PLAN, location: drawer.id, w: 0)
  mark(PLAN, location: drawer.id, color: 'mauve')
  mark(PLAN, equipment: 'IT999999999')
  check 'no target, outside, empty, unknown colour and unknown item are refused', M.count == count, M.count - count
  marker = M.new(floor_plan: PLAN, storage_location_id: drawer.id, repository_row_id: buffer.id, x: 0, y: 0, w: 0.1, h: 0.1)
  check 'two targets are invalid', !marker.valid?
  marker.repository_row_id = nil
  marker.storage_location_id = nil
  check 'the database refuses a rectangle without a target', (begin
    M.transaction(requires_new: true) { marker.save!(validate: false) }
    false
  rescue ActiveRecord::StatementInvalid
    true
  end)
  mark(PLAN, location: drawer.id, x: 70)
end

section '5. Redirect on, table view kept' do
  res, = page(WEB, '/storage_locations')
  check 'root redirects to the floor plan', res.code == '302' && res['location'].end_with?('/obt/map'), [res.code, res['location']]
  res, = page(WEB, '/storage_locations?view=table')
  check '?view=table stays', res.code == '200', res.code
  res, = page(WEB, "/storage_locations?parent_id=#{freezer.id}")
  check 'inside a location stays', res.code == '200', res.code
  res = WEB.call(:get, '/storage_locations.json')
  check 'the table data stays', res.code == '200', res.code
end

section '6. The page: colours, panel, highlight, keyboard list' do
  res, doc = page(WEB, '/obt/map')
  list = doc.css('[data-e2e=obt-map-list] a').map { |a| a.text.strip }
  check 'the list names each rectangle and its colour in words',
        list.include?("#{freezer.name} (blue)") && list.include?("#{drawer.name} (red)") && list.include?("#{centrifuge.name} (green)"), list
  check 'three rectangles drawn, labelled', doc.css('svg rect.obt-marker').size == 3 && doc.css('svg text').size == 3
  res, doc = page(WEB, "/obt/map?location_id=#{box.id}")
  current = doc.css('[data-e2e=obt-map-list] a[aria-current]').map { |a| a.text.strip }
  panel = doc.at_css('[data-e2e=obt-map-panel]')&.text.to_s
  check 'an unmarked box highlights its nearest marked ancestor', current == ["#{freezer.name} (blue)"], current
  check 'panel: path, colour inherited, items', panel.include?("#{freezer.name} > #{rack.name} > #{box.name}") && panel.include?('(blue)') && panel.include?(buffer.name), panel.squish
  res, doc = page(WEB, "/obt/map?row_id=#{centrifuge.id}")
  check 'equipment is highlighted by ?row_id', doc.css('[data-e2e=obt-map-list] a[aria-current]').text.include?(centrifuge.name)
  res, doc = page(WEB, "/obt/find?q=#{CGI.escape(buffer.name)}")
  check 'Find: "Show on map" for the placement', doc.css('a').any? { |a| a['href'] == "/obt/map?location_id=#{box.id}" }
  res, doc = page(WEB, "/obt/find?q=#{CGI.escape(centrifuge.name)}&located=1")
  check 'Find: marked equipment has a location and a map link', doc.css('a').any? { |a| a['href'] == "/obt/map?row_id=#{centrifuge.id}" }, doc.css('table').text.squish
  res, doc = page(WEB, "/obt/find?inventory[]=#{EQUIPMENT.repo.id}&colour=blue")
  names = doc.css('table[data-e2e=obt-find-main] td:first-child').map { |td| td.text.strip }
  check 'Find: sticker colour filter (inherited from the freezer)', names == [buffer.name], names
  res, doc = page(WEB, "/obt/find?inventory[]=#{EQUIPMENT.repo.id}&colour=green")
  names = doc.css('table[data-e2e=obt-find-main] td:first-child').map { |td| td.text.strip }
  check 'Find: sticker colour of a marked equipment item', names == [centrifuge.name], names
end

section '7. Permissions' do
  res, = page(VIEW, '/obt/map')
  check 'a viewer may or may not read, as SciNote says', res.code == (TEAM.permission_granted?(VIEWER, TeamPermissions::STORAGE_LOCATIONS_READ) ? '200' : '403'), res.code
  count = [M.count, P.count]
  [[VIEW, VIEWER], [NORM, NORMAL]].each do |client, user|
    next if can_create?(user)

    res = form(client, :post, '/obt/map/markers', { plan: PLAN.id, location: rack.id, x: 1, y: 1, w: 5, h: 5 })
    check "#{user.full_name.split[1]} without create permission: 403", res.code == '403', res.code
    form(client, :delete, "/obt/map/plans/#{PLAN.id}")
    upload(client, '/obt/map/plans', { 'name' => 'Nope' }, png)
    _, doc = page(client, '/obt/map?edit=1')
    check 'and no edit controls', doc.css('[data-obt-map-form]').empty? && doc.text.exclude?('Edit floor plan')
  end
  check 'nothing changed', [M.count, P.count] == count, [count, [M.count, P.count]]
  check 'at least one of the two roles lacks create permission (the check above ran)', !can_create?(VIEWER) || !can_create?(NORMAL)
  res = WEB.call(:post, '/obt/map/markers', { plan: PLAN.id, location: rack.id }, form: true)
  check 'without a CSRF token: nothing is written', !M.exists?(storage_location_id: rack.id), res.code
end

section '8. Hidden targets come back; cascades' do
  drawer.discard
  centrifuge.update!(archived: true, archived_by: U, archived_on: Time.current)
  _, doc = page(WEB, '/obt/map')
  check 'deleted location and archived item are not drawn', doc.css('svg rect.obt-marker').size == 1, doc.css('svg text').map(&:text)
  _, doc = page(WEB, '/obt/map?edit=1')
  check 'edit mode lists them as hidden', doc.text.include?("SL#{drawer.id}") && doc.text.include?("IT#{centrifuge.id}")
  drawer.undiscard
  centrifuge.update!(archived: false, restored_by: U, restored_on: Time.current)
  _, doc = page(WEB, '/obt/map')
  check 'restoring brings them back', doc.css('svg rect.obt-marker').size == 3
  RepositoryRow.where(id: centrifuge.id).delete_all
  check 'hard-deleting the item removes its rectangle', !M.exists?(repository_row_id: centrifuge.id)
  spare = inventory
  thing = item(spare, nil)
  mark(PLAN, equipment: "IT#{thing.id}", x: 40, y: 50)
  check 'marked', M.exists?(repository_row_id: thing.id)
  RepositoryCell.where(repository_row_id: thing.id).delete_all
  RepositoryRow.where(repository_id: spare.repo.id).delete_all
  check 'deleting the inventory items in bulk removes the rectangle', !M.exists?(repository_row_id: thing.id)
end

section '9. Delete a room; redirect off again' do
  res = form(WEB, :delete, "/obt/map/plans/#{PLAN.id}")
  check 'the room and its rectangles are gone', res.code == '302' && P.of_team(TEAM).none? && M.where(floor_plan_id: PLAN.id).none?, res.code
  res, = page(WEB, '/storage_locations')
  check 'Locations is the table again', res.code == '200', res.code
end

finish!
