# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Images pasted / dropped into collaborative Notes are stored as task images (lib/openbench_task_layout/note_images.rb,
# NoteImagesController, claim in InternalController#store / #restore, referenced-only copies in task_copy.rb, removed-images listing).
# Run: OBT_BASE=http://<host>:3000 OBT_PASSWORD_FILE=<file with the admin password> \
#        .trial/bin/app.sh bin/rails runner addons/openbench_task_layout/test/notes_image_upload_check.rb
# In-process requests use the REAL controller stack (ActionDispatch::Integration::Session through the middleware, Warden login, forgery
# protection off in this process only); the live part (OBT_BASE) checks CSRF, the body limit and the running app. Creates a disposable
# synthetic project ("OBT QA Note Upload ...") and synthetic users, and deletes them afterwards. Any failed assertion => exit 1.
require 'net/http'
ActiveRecord::Base.logger = nil
Rails.logger.level = Logger::WARN

RESULTS = []
def check(label, ok, detail = nil)
  RESULTS << [label, ok ? true : false]
  puts "#{ok ? 'PASS' : 'FAIL'} #{label}#{detail ? "  (#{detail})" : ''}"
end

ActionController::Base.allow_forgery_protection = false
Warden.test_mode!
include Warden::Test::Helpers # rubocop:disable Style/MixinUsage
NI = OpenbenchTaskLayout::NoteImages
PREFIX = 'OBT QA Note Upload '

def new_session(user)
  s = ActionDispatch::Integration::Session.new(Rails.application)
  ActiveSupport::ExecutionContext.nestable = false
  s.host! 'localhost'
  login_as(user, scope: :user)
  s
end

def mkuser(tag)
  u = User.new(full_name: "OBT upload check #{tag}", initials: 'OU', email: "obt-uploadcheck-#{tag}-#{SecureRandom.hex(3)}@example.invalid",
               password: (pw = "Aa1!#{SecureRandom.hex(8)}"), password_confirmation: pw)
  u.skip_confirmation! if u.respond_to?(:skip_confirmation!)
  u.confirmed_at ||= Time.current
  u.save!(validate: false)
  u
end

def join(user, team, role, by)
  UserAssignment.create!(user: user, assignable: team, user_role: UserRole.find_by!(name: role), assigned: :manually, assigned_by: by)
  user.update_columns(current_team_id: team.id)
end

DIR = Dir.mktmpdir('obt-upload-check')
def fixture(name, bytes) = File.join(DIR, name).tap { |p| File.binwrite(p, bytes) }

def vips_file(name, &blk)
  path = File.join(DIR, name)
  blk.call(path)
  path
end

# project / experiment / task roles (SciNote checks the assignments of the object itself)
def grant(user, role, objs, by)
  objs.each do |o|
    UserAssignment.find_or_initialize_by(user: user, assignable: o).update!(user_role: UserRole.find_by!(name: role), assigned: :manually, assigned_by: by)
  end
end

def upload(session, task_id, path, type = 'image/png', name: nil, params: nil)
  file = Rack::Test::UploadedFile.new(path, type, true, original_filename: name || File.basename(path))
  session.post "/obt/tasks/#{task_id}/notes/images", params: params || { file: file }, headers: { 'ACCEPT' => 'application/json' }
  [session.response.status, (JSON.parse(session.response.body) rescue session.response.body)] # rubocop:disable Style/RescueModifier
end

def asset_of(token) = TinyMceAsset.find_by(id: Base62.decode(token))
def stored_bytes(asset) = asset.image.blob.download

admin = User.find_by!(email: 'admin@example.org')
team = admin.teams.first
project = nil
users = []
team2 = nil
begin
  # ---------------- fixtures ----------------
  noise = ->(w, h) { Vips::Image.gaussnoise(w, h).cast(:uchar).bandjoin([Vips::Image.gaussnoise(w, h).cast(:uchar)] * 2) }
  png = vips_file('gel.png') { |p| noise.(120, 90).pngsave(p) }
  big_png = vips_file('big.png') { |p| noise.(600, 400).pngsave(p) }
  jpg = vips_file('blot.jpg') { |p| noise.(300, 200).jpegsave(p) }
  webp = vips_file('plate.webp') { |p| noise.(200, 150).webpsave(p) }
  png16 = vips_file('rgba16.png') { |p| noise.(64, 64).bandjoin(255).cast(:ushort).pngsave(p, bitdepth: 16) }
  # a real 2-frame animated WebP, assembled from a lossless frame (VP8X + ANIM + 2 x ANMF); libvips here writes no animations
  frame = vips_file('frame.webp') { |p| Vips::Image.black(20, 20, bands: 3).webpsave(p, lossless: true) }
  vp8l = File.binread(frame)[12..]   # the VP8L chunk (fourcc + size + data + pad)
  le24 = ->(n) { [n].pack('V')[0, 3] }
  chunk = ->(fourcc, data) { fourcc + [data.bytesize].pack('V') + data + (data.bytesize.odd? ? "\0" : '') }
  anmf = chunk.('ANMF', le24.(0) + le24.(0) + le24.(19) + le24.(19) + le24.(100) + "\0" + vp8l)
  body = chunk.('VP8X', [0x02].pack('C') + "\0\0\0" + le24.(19) + le24.(19)) + chunk.('ANIM', [0].pack('V') + [0].pack('v')) + anmf + anmf
  anim_webp = fixture('anim.webp', "RIFF#{[4 + body.bytesize].pack('V')}WEBP#{body}".b)
  gif = vips_file('plot.gif') { |p| Vips::Image.black(20, 20, bands: 3).gifsave(p) }
  tif = vips_file('scan.tif') { |p| Vips::Image.black(20, 20, bands: 3).tiffsave(p) }
  wide = vips_file('wide.png') { |p| Vips::Image.black(16_385, 1).pngsave(p) }
  huge = vips_file('huge.png') { |p| Vips::Image.black(6000, 5000).pngsave(p) }   # 30 Mpx, small file
  bytes = File.binread(png)
  # APNG: an acTL chunk right after IHDR (8 signature + 25 IHDR bytes)
  actl = [8].pack('N') + 'acTL' + [2, 0].pack('NN') + "\0\0\0\0"
  apng = fixture('anim.png', bytes[0, 33] + actl + bytes[33..])
  # a VP8X WebP container with the animation flag and no frames (single-frame / empty animation container)
  vp8x = 'VP8X' + [10].pack('V') + [0x02, 0, 0, 0].pack('C4') + [19, 0, 0].pack('C3') + [19, 0, 0].pack('C3')
  anim_flag_webp = fixture('flag.webp', "RIFF#{[4 + vp8x.bytesize].pack('V')}WEBP#{vp8x}".b)
  bad_len_png = fixture('badlen.png', bytes[0, 8] + [0x7fffffff].pack('N') + 'IHDR' + bytes[16..])
  trunc = { 'png' => fixture('trunc.png', File.binread(big_png)[0, File.size(big_png) / 2]),
            'jpg' => fixture('trunc.jpg', File.binread(jpg)[0, File.size(jpg) / 2]),
            'webp' => fixture('trunc.webp', File.binread(webp)[0, File.size(webp) / 2]) }
  corrupt = { 'png' => big_png, 'jpg' => jpg, 'webp' => webp }.to_h do |k, p|
    b = File.binread(p).dup
    mid = b.bytesize / 2
    (mid...(mid + 64)).each { |i| b.setbyte(i, b.getbyte(i) ^ 0xA5) }
    [k, fixture("corrupt.#{k}", b)]
  end
  svg = fixture('fig.png', '<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"/>')
  text = fixture('notes.png', 'hello, not an image')
  empty = fixture('empty.png', '')

  project = Project.create!(name: "#{PREFIX}#{Time.now.to_i}", team: team, created_by: admin)
  exp = Experiment.create!(name: 'OBT QA note upload', project: project, created_by: admin, last_modified_by: admin)
  extra = []   # users granted on every task created later
  mk_task = lambda do |name, x|
    MyModule.create!(name: name, experiment: exp, created_by: admin, last_modified_by: admin, x: x, y: 0, description: '<p>Synthetic upload note.</p>')
            .tap { |t| extra.each { |(u, role)| grant(u, role, [t], admin) } }
  end
  task = mk_task.('OBT QA note upload', 0)
  task2 = mk_task.('OBT QA note upload 2', 50)
  editor = mkuser('editor'); join(editor, team, 'Owner', admin); users << editor
  viewer = mkuser('viewer'); join(viewer, team, 'Viewer', admin); users << viewer
  outsider = mkuser('outsider'); users << outsider
  team2 = Team.create!(name: 'OBT QA upload other team', created_by: admin)
  join(editor, team2, 'Owner', admin)   # the editor's SELECTED team is now another team
  scope = [project, exp, task, task2]
  grant(editor, 'Owner', scope, admin); grant(viewer, 'Viewer', scope, admin)
  extra << [editor, 'Owner']
  check 'fixture: the editor has another team selected', editor.reload.current_team_id == team2.id

  s = new_session(editor)

  # ---------------- accepted uploads and the record ----------------
  code, j = upload(s, task.id, png, 'image/jpeg', name: 'screenshot.jpg')   # PNG bytes, declared + named as JPEG
  a = code == 200 && asset_of(j['token'])
  check 'editor: PNG upload -> 200 with a token', code == 200 && j['token'].to_s.match?(/\A[0-9a-zA-Z]+\z/), [code, j].inspect
  check 'record: task-owned TinyMceAsset in the TASK team (not the selected team), saved false', a && a.object == task && a.team_id == task.team.id && a.saved == false
  check 'record: content type from the bytes (image/png), metadata from the validated decode, no analysis needed',
        a && a.image.blob.content_type == 'image/png' && a.image.blob.metadata['width'] == 120 && a.image.blob.metadata['height'] == 90 && a.image.blob.analyzed?
  check 'record: stored byte for byte', a && stored_bytes(a) == File.binread(png)
  check 'record: a cleanup job is scheduled for it', Delayed::Job.where('handler LIKE ?', "%delete_unsaved_image%").where('handler LIKE ?', "%- #{a&.id}\n%").exists?
  { 'JPEG' => [jpg, 'image/jpeg'], 'WebP' => [webp, 'image/webp'], '16-bit RGBA PNG' => [png16, 'image/png'] }.each do |label, (path, type)|
    code, j = upload(s, task.id, path, type)
    ok = code == 200 && (x = asset_of(j['token'])) && stored_bytes(x) == File.binread(path)
    check "#{label}: 200, stored byte for byte", ok, [code, j].inspect
  end
  code, = upload(s, task.id, png, '')
  check 'empty declared type: decided by content -> 200', code == 200, code.to_s

  # ---------------- refusals (nothing created) ----------------
  count = -> { TinyMceAsset.where(object: task).count + TinyMceAsset.where(object: task2).count }
  blobs = -> { ActiveStorage::Blob.count }
  before = [count.(), blobs.()]
  { 'GIF' => [gif, 422, /PNG, JPEG or WebP/], 'TIFF' => [tif, 422, /PNG, JPEG or WebP/], 'SVG named .png' => [svg, 422, /PNG, JPEG or WebP/],
    'text named .png' => [text, 422, /PNG, JPEG or WebP/], 'empty file' => [empty, 422, /empty/], 'APNG' => [apng, 422, /Animated/],
    'animated WebP' => [anim_webp, 422, /Animated/], 'WebP animation container (flag only)' => [anim_flag_webp, 422, /Animated/],
    'PNG chunk length beyond the file' => [bad_len_png, 422, /readable/], '16385 px wide' => [wide, 422, /too large/],
    '30 Mpx' => [huge, 422, /too large/] }.each do |label, (path, want, msg)|
    code, j = upload(s, task.id, path)
    check "#{label} -> #{want}", code == want && j.is_a?(Hash) && j['error'].to_s.match?(msg), [code, j].inspect
  end
  %w(png jpg webp).each do |k|
    code, = upload(s, task.id, trunc[k]); check "truncated #{k} -> 422", code == 422, code.to_s
  end
  code, = upload(s, task.id, corrupt['png']); check 'corrupt png (bytes flipped mid-stream) -> 422', code == 422, code.to_s
  s.post "/obt/tasks/#{task.id}/notes/images", params: { other: 'x' }, headers: { 'ACCEPT' => 'application/json' }
  check 'no file -> 422', s.response.status == 422, s.response.status.to_s
  s.post "/obt/tasks/#{task.id}/notes/images", params: { file: 'just a string' }, headers: { 'ACCEPT' => 'application/json' }
  check 'file as a string -> 422', s.response.status == 422, s.response.status.to_s
  s.post "/obt/tasks/#{task.id}/notes/images", params: { file: [Rack::Test::UploadedFile.new(png, 'image/png')] }, headers: { 'ACCEPT' => 'application/json' }
  check 'file as an array -> 422', s.response.status == 422, s.response.status.to_s
  big = fixture('big.bin', bytes + Random.bytes(11 * 1024 * 1024))
  code, = upload(s, task.id, big)
  check 'an 11 MiB upload -> 413 (body limit, before parsing)', code == 413, code.to_s
  check 'refusals created no asset and no blob', [count.(), blobs.()] == before, "#{before} -> #{[count.(), blobs.()]}"
  # flipped bytes inside JPEG / WebP entropy-coded data can still decode (garbled pixels): accepted only when the full decode succeeds
  %w(jpg webp).each do |k|
    code, j = upload(s, task.id, corrupt[k])
    ok = code == 422 || (code == 200 && (x = asset_of(j['token'])) && Vips::Image.new_from_buffer(stored_bytes(x), '', fail_on: :error).avg)
    check "corrupt #{k}: either refused or fully decodable (#{code})", ok, code.to_s
  end
  before = [count.(), blobs.()]
  # ---------------- permissions and task state ----------------
  code, = upload(new_session(viewer), task.id, png); check 'viewer -> 403', code == 403, code.to_s
  code, = upload(new_session(outsider), task.id, png); check 'non-member -> 403', code == 403, code.to_s
  code, = upload(s, 999_999_999, png); check 'unknown task -> 404', code == 404, code.to_s
  task2.update_columns(provisioning_status: MyModule.provisioning_statuses[:in_progress])
  code, = upload(s, task2.id, png); check 'task still being copied -> 503', code == 503, code.to_s
  task2.update_columns(provisioning_status: MyModule.provisioning_statuses[:done], archived: true)
  code, = upload(s, task2.id, png); check 'archived task -> 403', code == 403, code.to_s
  task2.update_columns(archived: false)
  ENV['OBT_COLLAB_NOTES'] = 'off'
  code, = upload(s, task.id, png); check 'collaborative Notes off -> 403', code == 403, code.to_s
  ENV.delete('OBT_COLLAB_NOTES')
  check 'permission refusals created no asset', [count.(), blobs.()] == before

  # ---------------- slot ----------------
  NI::SLOT.lock
  code, j = upload(s, task.id, png)
  NI::SLOT.unlock
  check 'slot busy -> 429 at once, nothing created', code == 429 && j['error'].to_s.include?('busy') && [count.(), blobs.()] == before, [code, j].inspect

  # ---------------- storage write failure inside the transaction ----------------
  key = nil
  failing = Module.new do
    define_method(:upload_without_unfurling) do |io|
      key = self.key
      super(io)
      raise IOError, 'injected after the write'
    end
  end
  ActiveStorage::Blob.prepend(failing)
  begin
    code, = upload(s, task.id, png)
  ensure
    failing.send(:remove_method, :upload_without_unfurling)
  end
  check 'write that stores then raises -> 500, rolled back (no asset, no blob row)', code == 500 && [count.(), blobs.()] == before, "#{code} #{[count.(), blobs.()]}"
  check 'write that stores then raises -> the written key is deleted', key && !ActiveStorage::Blob.service.exist?(key), key.to_s

  # ---------------- caps (store! directly from threads: the slot is bypassed) ----------------
  allow = ->(_t) { true }
  uf = -> { ActionDispatch::Http::UploadedFile.new(tempfile: File.open(png), filename: 'x.png', type: 'image/png') }
  silence_warnings do
    pending_now = TinyMceAsset.where(object: task, saved: false).count
    NI.const_set(:TASK_PENDING, pending_now + 1)
  end
  race = lambda do |task_ids|
    threads = task_ids.map do |tid|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          NI.store!(tid, uf.(), 'image/png', 120, 90, allowed: allow)
        rescue NI::Refused => e
          e
        end
      end
    end
    threads.map(&:value)
  end
  r = race.([task.id, task.id])
  check 'task cap: two uploads to one task at cap-1 -> one stored, one quota refusal (429)',
        r.count { |x| x.is_a?(String) } == 1 && r.count { |x| x.is_a?(NI::Refused) && x.status == :too_many_requests } == 1, r.map(&:to_s).inspect
  check 'task cap: persisted pending count == cap', TinyMceAsset.where(object: task, saved: false).count == NI::TASK_PENDING
  silence_warnings do
    NI.const_set(:TASK_PENDING, 20)
    NI.const_set(:TEAM_PENDING, TinyMceAsset.where(team_id: team.id, saved: false).count + 1)
  end
  r = race.([task2.id, task.id.then { mk_task.('OBT QA note upload 3', 100).id }])
  check 'team cap: uploads to two DIFFERENT tasks at cap-1 -> one stored, one refusal',
        r.count { |x| x.is_a?(String) } == 1 && r.count { |x| x.is_a?(NI::Refused) && x.status == :too_many_requests } == 1, r.map(&:to_s).inspect
  silence_warnings { NI.const_set(:TEAM_PENDING, 200) }
  ENV['OBT_NOTE_IMAGES_TEAM_BYTES'] = (NI.team_bytes(team.id) + 10).to_s
  code, j = upload(s, task.id, png)
  check 'team byte cap (counts every task image of the team) -> 413, nothing created', code == 413 && j['error'].to_s.include?('storage limit'), [code, j].inspect
  ENV.delete('OBT_NOTE_IMAGES_TEAM_BYTES')

  # ---------------- authorization after the locks ----------------
  demoted = mkuser('demoted'); join(demoted, team, 'Owner', admin); users << demoted
  grant(demoted, 'Owner', scope, admin)
  ds = new_session(demoted)
  holder_ready = Queue.new; holder_go = Queue.new
  holder = Thread.new do
    ActiveRecord::Base.connection_pool.with_connection do
      ActiveRecord::Base.transaction do
        Team.lock.find(team.id); holder_ready << 1; holder_go.pop
      end
    end
  end
  holder_ready.pop
  n_before = TinyMceAsset.where(object: task).count
  up = Thread.new { ActiveRecord::Base.connection_pool.with_connection { upload(ds, task.id, png) } }
  sleep 1.5   # the upload passed the first check and waits for the team lock
  waiting = up.alive? && ActiveRecord::Base.connection.select_value("SELECT count(*) FROM pg_locks WHERE NOT granted").to_i.positive?
  check 'demotion fixture: the upload is waiting for a lock', waiting
  ActiveRecord::Base.connection_pool.with_connection do
    UserAssignment.where(user: demoted).update_all(user_role_id: UserRole.find_by!(name: 'Viewer').id)
  end
  holder_go << 1; holder.join
  code, = up.value
  check 'demoted (committed elsewhere) while waiting for the team lock -> 403, nothing created',
        code == 403 && TinyMceAsset.where(object: task).count == n_before, code.to_s

  # ---------------- bounded lock wait ----------------
  rdy = Queue.new; gogo = Queue.new
  locker = Thread.new { ActiveRecord::Base.connection_pool.with_connection { ActiveRecord::Base.transaction { MyModule.lock.find(task.id); rdy << 1; gogo.pop } } }
  rdy.pop
  n0 = TinyMceAsset.where(object: task).count
  t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  code, j = upload(s, task.id, png)
  waited = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0
  gogo << 1; locker.join
  check 'task row held elsewhere: the upload gives up after the lock timeout (503), nothing created, slot free again',
        code == 503 && waited < 10 && TinyMceAsset.where(object: task).count == n0 && !NI::SLOT.locked?, "#{code} #{waited.round(1)}s #{j}"
  code, = upload(s, task.id, png)
  check 'after the lock timeout the next upload succeeds', code == 200, code.to_s
  # compressed PNG metadata over the bound is refused before libvips
  ztxt = 'Comment'.b + "\0\0".b + Zlib::Deflate.deflate('x' * 2_000_000)
  zchunk = [ztxt.bytesize].pack('N') + 'zTXt' + ztxt + [Zlib.crc32('zTXt' + ztxt)].pack('N')
  meta_png = fixture('meta.png', bytes[0, 33] + zchunk + bytes[33..])
  code, j = upload(s, task.id, meta_png)
  check 'PNG with a highly compressed zTXt chunk (inflates to 2 MB) -> 422 (metadata bound)', code == 422 && j['error'].to_s.include?('metadata'), [code, j].inspect
  # several small chunks, each under the bound, together over it -> refused; a normal colour profile -> accepted
  small = ->(n) { t = "Comment\0\0".b + Zlib::Deflate.deflate('y' * 400_000); [t.bytesize].pack('N') + 'zTXt' + t + [Zlib.crc32('zTXt' + t)].pack('N') }
  many = fixture('many.png', bytes[0, 33] + (small.(0) * 3) + bytes[33..])
  code, = upload(s, task.id, many)
  check 'PNG with three zTXt chunks of 400 KB inflated each -> 422 (aggregate bound)', code == 422, code.to_s
  bad_t = "Comment\0\0".b + Zlib::Deflate.deflate('z' * 50_000)[0, 40]   # valid CRC, incomplete deflate stream
  badz = fixture('badz.png', bytes[0, 33] + [bad_t.bytesize].pack('N') + 'zTXt' + bad_t + [Zlib.crc32('zTXt' + bad_t)].pack('N') + bytes[33..])
  n_before = [TinyMceAsset.count, ActiveStorage::Blob.count]
  code, j = upload(s, task.id, badz)
  check 'PNG with an incomplete compressed zTXt stream -> 422, nothing created', code == 422 && [TinyMceAsset.count, ActiveStorage::Blob.count] == n_before, [code, j].inspect
  empty_z = "Comment\0\0".b + Zlib::Deflate.deflate('')
  empties = ([empty_z.bytesize].pack('N') + 'zTXt' + empty_z + [Zlib.crc32('zTXt' + empty_z)].pack('N')) * 5000
  NI::SLOT.locked? && NI::SLOT.unlock
  code, j = upload(s, task.id, fixture('empties.png', bytes[0, 33] + empties + bytes[33..]))
  check 'PNG with 5000 empty compressed metadata chunks -> 422 early (count bound), slot released', code == 422 && j['error'].to_s.include?('metadata') && !NI::SLOT.locked?, [code, j].inspect
  many = bytes[0, 33] + (([0].pack('N') + 'tEXt' + [Zlib.crc32('tEXt')].pack('N')) * 25_000) + bytes[33..]
  t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  code, j = upload(s, task.id, fixture('chunks.png', many))
  took = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0
  check 'PNG with 25000 tiny chunks -> 422 promptly (chunk count bound)', code == 422 && j['error'].to_s.include?('chunks') && took < 3, "#{code} #{took.round(2)}s #{j}"
  jb = File.binread(jpg)
  com = jb[0, 2] + ("\xFF\xFE".b + [6].pack('n') + "\xFF\xDA\0\0".b) * 150 + jb[2..]   # FF DA only inside COM payloads
  code, = upload(s, task.id, fixture('com.jpg', com))
  check 'JPEG with FF DA bytes inside metadata (not scans) -> accepted (marker-aware walk)', code == 200, code.to_s
  prog = vips_file('prog.jpg') { |p| noise.(64, 64).jpegsave(p, interlace: true) }
  real = NI.jpeg_scans(prog)
  check 'a progressive JPEG has several real scans (walk counts them)', real.between?(2, 20), real.to_s
  # a progressive JPEG whose scan sequence (SOS header + entropy data) is repeated past the bound
  pb = File.binread(prog)
  first = pb.index("\xFF\xDA".b); eoi = pb.rindex("\xFF\xD9".b)
  nxt = pb.index(/\xFF[^\x00\xD0-\xD7]/n, first + 2 + pb.byteslice(first + 2, 2).unpack1('n'))
  one_scan = pb.byteslice(first, nxt - first)
  many_scans = pb.byteslice(0, first) + (one_scan * 120) + pb.byteslice(eoi..)
  check 'the walk counts repeated scans and stops past the bound', NI.jpeg_scans(fixture('many.jpg', many_scans)) == NI::MAX_JPEG_SCANS + 1
  sos = "\xFF\xDA".b + [8].pack('n') + "\x01\x01\x00\x00\x3F\x00".b
  fill_rst = "\xFF\xD8".b + (sos + "ab\xFF\xFF\xD0cd\xFF\x00ef".b) * 120 + "\xFF\xD9".b
  stray2 = "\xFF\xD8".b + ("\x55\x66".b + sos + "ab".b) * 120 + "\xFF\xD9".b             # stray bytes BETWEEN segments
  stray3 = "\xFF\xD8".b + ("\xFF\x00\x77".b + sos + "ab".b) * 120 + "\xFF\xD9".b         # FF 00 (stuffed-looking) between segments
  check 'FF 00 between segments is stray data, not a marker: scans still counted', NI.jpeg_scans(fixture('stray3.jpg', stray3)) == NI::MAX_JPEG_SCANS + 1
  check 'the walk resynchronizes after stray bytes between segments and keeps counting', NI.jpeg_scans(fixture('stray.jpg', stray2)) == NI::MAX_JPEG_SCANS + 1
  check 'the walk skips fill bytes before restart markers and keeps counting', NI.jpeg_scans(fixture('fill.jpg', fill_rst)) == NI::MAX_JPEG_SCANS + 1
  code, j = upload(s, task.id, fixture('many2.jpg', many_scans))
  check 'JPEG with over 100 scans -> 422 (scan bound)', code == 422 && j['error'].to_s.include?('scans'), [code, j].inspect
  code, = upload(s, task.id, jpg)
  check 'a normal JPEG right after -> 200 (slot free)', code == 200, code.to_s
  iccp_t = "sRGB-ish\0\0".b + Zlib::Deflate.deflate(Random.bytes(3000))
  iccp = fixture('iccp.png', bytes[0, 33] + [iccp_t.bytesize].pack('N') + 'iCCP' + iccp_t + [Zlib.crc32('iCCP' + iccp_t)].pack('N') + bytes[33..])
  code, = upload(s, task.id, iccp)
  check 'PNG with a small colour profile (iCCP) -> accepted', code == 200, code.to_s

  # ---------------- claim, cleanup ----------------
  _, j1 = upload(s, task.id, png); a1 = asset_of(j1['token'])
  _, j2 = upload(s, task.id, png); a2 = asset_of(j2['token'])
  _, jf = upload(s, task2.id, png); foreign = asset_of(jf['token'])
  html = %(<p>t <img data-mce-token="#{j1['token']}"> <img data-mce-token='0#{Base62.encode(a2.id)}'> <img data-mce-token="#{jf['token']}"></p><p>data-mce-token="#{Base62.encode(a2.id)}"</p>)
  NI.claim!(task, html)
  check 'claim!: own canonical and leading-zero alias tokens claimed', a1.reload.saved && a2.reload.saved
  check 'claim!: another task\'s token not claimed', foreign.reload.saved == false
  _, j3 = upload(s, task.id, png); a3 = asset_of(j3['token'])
  NI.claim!(task, %(<p>data-mce-token="#{j3['token']}" mentioned in text</p>))
  check 'claim!: a token merely mentioned in text is not claimed', a3.reload.saved == false
  TinyMceAsset.delete_unsaved_image(a3.id)
  check 'cleanup: removes an unclaimed upload', !TinyMceAsset.exists?(a3.id)
  TinyMceAsset.delete_unsaved_image(a1.id)
  check 'cleanup: keeps a claimed image', TinyMceAsset.exists?(a1.id)
  check 'claim!: a token whose image was cleaned up is not an error (the store commits; the image shows "Image unavailable")',
        (NI.claim!(task, %(<img data-mce-token="#{j3['token']}">)) rescue :raised).zero?
  # cleanup and claim serialize on the row lock: cleanup holding the lock, claim waits and then finds nothing to claim
  _, j4 = upload(s, task.id, png); a4 = asset_of(j4['token'])
  go = Queue.new; locked = Queue.new
  cleaner = Thread.new do
    ActiveRecord::Base.connection_pool.with_connection do
      TinyMceAsset.transaction { x = TinyMceAsset.lock.find(a4.id); locked << 1; go.pop; x.destroy unless x.saved }
    end
  end
  locked.pop
  claimer = Thread.new { ActiveRecord::Base.connection_pool.with_connection { NI.claim!(task, %(<img data-mce-token="#{j4['token']}">)) } }
  sleep 0.5; go << 1; cleaner.join
  check 'cleanup first, concurrent claim waits and claims nothing', claimer.value.zero? && !TinyMceAsset.exists?(a4.id)

  # guessed reference: the current description already holds the id the upload will get
  nxt = ActiveRecord::Base.connection.select_value("SELECT last_value FROM tiny_mce_assets_id_seq").to_i
  guesses = (1..5).map { |i| %(<img data-mce-token="#{Base62.encode(nxt + i)}">) }.join
  OpenbenchTaskLayout.with_note_writer { task.update!(description: "<p>Guess #{guesses}</p>") }
  _, jg = upload(s, task.id, png); ag = asset_of(jg['token'])
  check 'guessed reference in the current description -> claimed at creation', ag&.saved == true, ag&.id.to_s

  # ---------------- removed-images listing (D8) ----------------
  OpenbenchTaskLayout.with_note_writer { task.update!(description: %(<p>Now <img data-mce-token="#{j1['token']}"></p>)) }
  v1 = OpenbenchTaskLayout::NoteVersion.create!(my_module: task, kind: 'checkpoint', content: %(<p><img data-mce-token="0#{Base62.encode(a2.id)}"></p>), created_at: 2.minutes.ago)
  v2 = OpenbenchTaskLayout::NoteVersion.create!(my_module: task, kind: 'checkpoint', content: %(<p>data-mce-token="#{Base62.encode(ag.id)}" as text</p>), created_at: 1.minute.ago)
  listing = NI.removed_images(task.id)
  by = listing[:images].to_h { |i| [Base62.decode(i[:token]), i[:versions]] }
  check 'listing: an image the note no longer shows is listed with the version that shows it (alias spelling)', by[a2.id] == [v1.id], by.inspect
  check 'listing: a version mentioning the token as text does not count', by[ag.id] == [], by.inspect
  check 'listing: an image the note shows is not listed; unclaimed uploads are not listed', !by.key?(a1.id) && !by.key?(foreign.id)
  vs = new_session(viewer)
  vs.get "/obt/tasks/#{task.id}/notes/removed_images", headers: { 'ACCEPT' => 'application/json' }
  check 'listing: readable by a task viewer (on demand endpoint)', vs.response.status == 200 && JSON.parse(vs.response.body)['images'].size == by.size, vs.response.status.to_s
  new_session(outsider).tap { |o| o.get "/obt/tasks/#{task.id}/notes/removed_images", headers: { 'ACCEPT' => 'application/json' }; check 'listing: non-member -> 403', o.response.status == 403, o.response.status.to_s }
  # budget: a version over the byte budget at the top stops the scan (strict newest-first prefix)
  silence_warnings { NI.const_set(:MAX_HTML, 1000) }
  OpenbenchTaskLayout::NoteVersion.create!(my_module: task, kind: 'checkpoint', content: "<p>#{'x' * 2000}</p>", created_at: Time.current)
  l2 = NI.removed_images(task.id)
  check 'listing: an oversized newest version ends the scan (nothing older searched), flagged', l2[:searched].zero? && l2[:scan_truncated], l2.except(:images).inspect
  silence_warnings { NI.const_set(:MAX_HTML, 20 * 1024 * 1024) }
  # pagination: every removed image is reachable (page size lowered to 2 for the check)
  OpenbenchTaskLayout::NoteVersion.where(my_module_id: task.id, kind: 'checkpoint').where('content LIKE ?', '<p>xxxx%').delete_all
  silence_warnings { NI.const_set(:MAX_LISTED, 1) }
  p1 = NI.removed_images(task.id)
  p2 = p1[:next_before] && NI.removed_images(task.id, before: p1[:next_before])
  all = (p1[:images] + (p2 ? p2[:images] : [])).to_h { |i| [Base62.decode(i[:token]), i[:versions]] }
  check 'listing: pages reach every removed image (oldest with its version)', p1[:images].size == 1 && p2 && all[a2.id] == [v1.id] && all.size == 2,
        [p1, p2].inspect
  vs.get "/obt/tasks/#{task.id}/notes/removed_images?before=#{p1[:next_before]}", headers: { 'ACCEPT' => 'application/json' }
  check 'listing: the endpoint takes the cursor', vs.response.status == 200 && JSON.parse(vs.response.body)['images'].size == p2[:images].size
  silence_warnings { NI.const_set(:MAX_LISTED, 100) }

  # ---------------- copy: only referenced CLAIMED images, every spelling re-pointed ----------------
  src = mk_task.('OBT QA note upload copy src', 150)
  _, jc = upload(s, src.id, png); claimed = asset_of(jc['token'])
  _, jp = upload(s, src.id, png); pend = asset_of(jp['token'])
  _, jv = upload(s, src.id, png); vonly = asset_of(jv['token'])
  vonly.update_columns(saved: true)
  OpenbenchTaskLayout.with_note_writer do
    src.update!(description: %(<p>A <img data-mce-token="#{jc['token']}"> B <img data-mce-token="00#{jc['token']}"> P <img data-mce-token="#{jp['token']}"></p>))
  end
  claimed.update_columns(saved: true)
  dst_exp = Experiment.create!(name: 'OBT QA note upload dst', project: project, created_by: admin, last_modified_by: admin)
  previous = ActiveJob::Base.queue_adapter
  ActiveJob::Base.queue_adapter = :test
  copy = src.deep_clone_to_experiment(admin, dst_exp)
  ActiveJob::Base.queue_adapter = previous
  MyModules::CopyContentJob.perform_now(admin.id, src.id, copy.id, skip_activities: true)
  copy = MyModule.find(copy.id)
  owned = copy.tiny_mce_assets.to_a
  toks = Nokogiri::HTML.fragment(copy.description).css('img[data-mce-token]').map { |i| i['data-mce-token'] }
  check 'copy: exactly one image cloned (the claimed referenced one)', owned.size == 1 && copy.done?, "#{owned.size} #{copy.provisioning_status}"
  check 'copy: canonical and alias spellings both point at the clone', owned.size == 1 && toks.first(2) == [Base62.encode(owned[0].id)] * 2, toks.inspect
  check 'copy: the clone has the same bytes', owned.size == 1 && stored_bytes(owned[0]) == stored_bytes(claimed)
  check 'copy: the unclaimed upload is not cloned (its token stays unresolvable in the copy)', toks[2] == jp['token'] && !copy.tiny_mce_assets.exists?(id: pend.id)

  # ---------------- live app (CSRF ON, real middleware, running server) ----------------
  if ENV['OBT_BASE'] && ENV['OBT_PASSWORD_FILE']
    base_uri = URI(ENV['OBT_BASE'])
    cookies = {}
    http = lambda do |req|
      req['Cookie'] = cookies.map { |k, v| "#{k}=#{v}" }.join('; ')
      res = Net::HTTP.start(base_uri.host, base_uri.port, read_timeout: 60) { |c| c.request(req) }
      Array(res.get_fields('Set-Cookie')).each { |c| n, v = c.split(';').first.split('=', 2); cookies[n] = v }
      res
    end
    csrf = ->(html) { html[/<meta name="csrf-token" content="([^"]+)"/, 1] }
    page = http.(Net::HTTP::Get.new(URI.join(base_uri.to_s, '/users/sign_in')))
    login = Net::HTTP::Post.new(URI.join(base_uri.to_s, '/users/sign_in'))
    login.set_form_data('authenticity_token' => csrf.(page.body), 'user[email]' => admin.email, 'user[password]' => File.read(ENV['OBT_PASSWORD_FILE']).strip)
    http.(login)
    token = csrf.(http.(Net::HTTP::Get.new(URI.join(base_uri.to_s, "/modules/#{task.id}/protocols"))).body)
    multipart = lambda do |path, csrf_token, body_bytes = File.binread(png), chunked: false|
      req = Net::HTTP::Post.new(URI.join(base_uri.to_s, path))
      req['Accept'] = 'application/json'
      req['X-CSRF-Token'] = csrf_token if csrf_token
      if chunked
        req['Transfer-Encoding'] = 'chunked'
        req['Content-Type'] = 'multipart/form-data; boundary=obtcheck'
        req.body_stream = StringIO.new("--obtcheck\r\nContent-Disposition: form-data; name=\"file\"; filename=\"x.png\"\r\nContent-Type: image/png\r\n\r\n#{body_bytes}\r\n--obtcheck--\r\n")
      else
        req.set_form([['file', StringIO.new(body_bytes), { filename: 'x.png', content_type: 'image/png' }]], 'multipart/form-data')
      end
      http.(req)
    end
    res = multipart.("/obt/tasks/#{task.id}/notes/images", token)
    check 'live: upload with session + CSRF token -> 200', res.code == '200' && JSON.parse(res.body)['token'], res.code
    res = multipart.("/obt/tasks/#{task.id}/notes/images", nil)
    check 'live: upload without the CSRF token -> refused', res.code != '200' && !(JSON.parse(res.body)['token'] rescue nil), res.code # rubocop:disable Style/RescueModifier
    huge_body = File.binread(png) + Random.bytes(11 * 1024 * 1024)
    ["/obt/tasks/#{task.id}/notes/images", "/obt/tasks/#{task.id}/notes/images/", "//obt//tasks/#{task.id}/notes/images"].each do |path|
      res = multipart.(path, token, huge_body, chunked: true)
      check "live: chunked 11 MiB to #{path} -> refused before the action (413 / 404 / 403)", %w(413 404 403).include?(res.code), res.code
    end
    res = multipart.("/obt/tasks/#{task.id}/notes/images.json", token)
    check 'live: .json suffix does not reach the action', res.code == '404', res.code
  else
    puts 'SKIP live HTTP part (set OBT_BASE and OBT_PASSWORD_FILE)'
  end
ensure
  begin
    ENV.delete('OBT_COLLAB_NOTES'); ENV.delete('OBT_NOTE_IMAGES_TEAM_BYTES')
    if project
      exp_ids = Experiment.where(project_id: project.id).pluck(:id)
      task_ids = MyModule.where(experiment_id: exp_ids).pluck(:id)
      OpenbenchTaskLayout::NoteDoc.where(my_module_id: task_ids).delete_all
      OpenbenchTaskLayout::NoteVersion.where(my_module_id: task_ids).delete_all
      TinyMceAsset.where(object_type: 'MyModule', object_id: task_ids).find_each { |x| x.image.purge if x.image.attached?; x.destroy }
      Activity.where(project_id: project.id).delete_all
      MyModule.where(id: task_ids).find_each(&:destroy!)
      Experiment.where(id: exp_ids).find_each(&:destroy!)
      project.destroy!
    end
    UserAssignment.where(user: users).delete_all
    users.each { |u| u.reload.destroy rescue u.delete } # rubocop:disable Style/RescueModifier
    team2&.destroy rescue team2&.delete # rubocop:disable Style/RescueModifier
  rescue StandardError => e
    puts "cleanup problem: #{e.class}: #{e.message}"
  end
  FileUtils.rm_rf(DIR)
end
failed = RESULTS.reject(&:last)
puts "#{RESULTS.size - failed.size}/#{RESULTS.size} passed"
exit!(failed.empty? ? 0 : 1)
