# frozen_string_literal: true

# Unit cases for deploy/bin/verify-blobs.rb (synthetic files and COPY text; no database).
# Run in the app image: apptainer exec --containall --bind deploy:/k <scinote.sif> ruby /k/test/verify-blobs-test.rb
require 'digest'
require 'tmpdir'
require 'fileutils'
load File.expand_path('../bin/verify-blobs.rb', __dir__)

$pass = 0
$fail = 0
def check(name, ok, detail = nil)
  ok ? $pass += 1 : $fail += 1
  puts "#{ok ? 'PASS' : 'FAIL'} #{name}#{ok || detail.nil? ? '' : "  (#{detail})"}"
end

BLOB_HDR = 'COPY public.active_storage_blobs (id, key, filename, content_type, metadata, service_name, byte_size, checksum, created_at) FROM stdin;'
ATT_HDR = 'COPY public.active_storage_attachments (id, name, record_type, record_id, blob_id, created_at) FROM stdin;'

def key(i) = format('k%027d', i).tr('0123456789', 'abcdefghij')   # 28 chars [a-z]

# files: { id => content }, opts: per blob overrides
def build(root, files, blobs_extra: {}, atts:, blob_hdr: BLOB_HDR, att_hdr: ATT_HDR, drop: [])
  rows = files.map do |id, content|
    k = blobs_extra.dig(id, :key) || key(id)
    unless drop.include?(id)
      p = File.join(root, k[0, 2], k[2, 2], k)
      FileUtils.mkdir_p(File.dirname(p))
      File.binwrite(p, content)
    end
    sum = blobs_extra[id]&.key?(:checksum) ? blobs_extra[id][:checksum] : Digest::MD5.base64digest(content)
    fname = blobs_extra.dig(id, :filename) || "file#{id}.png"
    svc = blobs_extra[id]&.key?(:service) ? blobs_extra[id][:service] : 'local'
    [id, k, fname, 'image/png', '{"identified":true}', svc.nil? ? '\\N' : svc, blobs_extra.dig(id, :size) || content.bytesize,
     sum.nil? ? '\\N' : sum, '2026-12-06 00:00:00'].join("\t")
  end
  att_rows = atts.map.with_index(1) { |(name, type, blob_id), i| [i, name, type, i, blob_id, '2026-12-06 00:00:00'].join("\t") }
  text = +"-- dump\n"
  text << "#{blob_hdr}\n#{rows.join("\n")}#{rows.empty? ? '' : "\n"}\\.\n\n" if blob_hdr
  text << "#{att_hdr}\n#{att_rows.join("\n")}#{att_rows.empty? ? '' : "\n"}\\.\n" if att_hdr
  text
end

def run(files, **kw)
  Dir.mktmpdir do |root|
    text = build(root, files, **kw)
    yield root if block_given?
    VerifyBlobs.verify(text, root)
  end
end

def run_main(files, **kw)
  Dir.mktmpdir do |dir|
    root = File.join(dir, 'root'); Dir.mkdir(root)
    text = build(root, files, **kw)
    yield root if block_given?
    File.write(File.join(dir, 'copy.txt'), text)
    rc = nil
    out = capture { rc = VerifyBlobs.main(['--root', root, '--copy-text', File.join(dir, 'copy.txt'), '--failed-list', File.join(dir, 'failed'),
                                           '--summary', File.join(dir, 'summary')]) }
    [rc, out, (File.binread(File.join(dir, 'failed')) rescue nil), (File.read(File.join(dir, 'summary')) rescue nil)]
  end
end

def capture
  old_out = $stdout; old_err = $stderr
  $stdout = StringIO.new; $stderr = StringIO.new
  yield
  $stdout.string + $stderr.string
ensure
  $stdout = old_out; $stderr = old_err
end
require 'stringio'

ORIG = ->(blob_id) { ['file', 'Asset', blob_id] }
img = "\x89PNG\r\n\x1a\nsynthetic".b

# decoding
check 'decode NULL', VerifyBlobs.decode('\\N').nil?
check 'decode escapes', VerifyBlobs.decode('a\\tb\\nc\\\\d\\101\\x42') == "a\tb\nc\\dAB"
check 'decode other \\c = c', VerifyBlobs.decode('x\\,y') == 'x,y'
check 'decode keeps UTF-8', VerifyBlobs.decode('Größe\\t') == "Größe\t"

f, w, = run({ 1 => img, 2 => 'b' * 10 }, atts: [ORIG.call(1), ORIG.call(2)])
check 'all originals present -> no failure', f.empty? && w.empty?, f.inspect

f, = run({ 1 => img }, atts: [ORIG.call(1)], blobs_extra: { 1 => { filename: 'tab\\there new\\nline back\\\\slash.png' } })
check 'escaped filename parses', f.empty?, f.inspect

f, w, = run({ 1 => img }, atts: [ORIG.call(1)], blobs_extra: { 1 => { checksum: nil } })
check 'NULL checksum -> size only, warning', f.empty? && w.any? { |x| x.include?('checksum NULL') }, [f, w].inspect

rc, out, failed, summary = run_main({ 1 => img, 2 => 'x' }, atts: [ORIG.call(1), ORIG.call(2)], drop: [2])
check 'missing original -> exit 1', rc == 1, out
check 'missing original -> failed list has k0k1/k2k3/key', failed == "#{key(2)[0, 2]}/#{key(2)[2, 2]}/#{key(2)}\0", failed.inspect
check 'summary counts', summary == "blobs=2 attachments=2\n", summary.inspect

rc, out, failed, = run_main({ 1 => img }, atts: [ORIG.call(1)]) do |root|
  p = File.join(root, key(1)[0, 2], key(1)[2, 2], key(1))
  b = File.binread(p); b.setbyte(3, b.getbyte(3) ^ 1); File.binwrite(p, b)     # same size, one bit flipped
end
check 'same-size corruption -> exit 1 (checksum)', rc == 1 && out.include?('checksum mismatch'), out
check 'same-size corruption -> listed for repair', failed.to_s.include?(key(1))

f, = run({ 1 => img, 2 => img }, atts: [ORIG.call(1), ORIG.call(2)]) do |root|
  p1 = File.join(root, key(1)[0, 2], key(1)[2, 2], key(1)); p2 = File.join(root, key(2)[0, 2], key(2)[2, 2], key(2))
  File.delete(p2); File.symlink(p1, p2)                                  # same bytes, but only through a link
end
check 'blob file that is a symlink -> failure', f.any? { |x| x.include?('symlink') }, f.inspect

f, = run({ 1 => img }, atts: [ORIG.call(1)], blobs_extra: { 1 => { size: 999 } })
check 'size mismatch -> failure', f.any? { |x| x.include?('size') }, f.inspect

f, w, = run({ 1 => img, 2 => 'v' }, atts: [ORIG.call(1), ['image', 'ActiveStorage::VariantRecord', 2]], drop: [2])
check 'missing variant -> failure (named derivative)', f.any? { |x| x.start_with?('derivative') && x.include?('missing') }, [f, w].inspect

f, w, = run({ 1 => img, 2 => 'p' }, atts: [ORIG.call(1), ['preview_image', 'ActiveStorage::Blob', 2]], drop: [2])
check 'missing Blob#preview_image -> failure (named derivative)', f.any? { |x| x.start_with?('derivative') }, [f, w].inspect

f, = run({ 1 => img, 2 => 'p' }, atts: [ORIG.call(1), ['preview_image', 'Asset', 2]], drop: [2])
check 'preview_image on another model is an original -> failure', f.any?, f.inspect

f, = run({ 2 => 'p' }, atts: [['image', 'ActiveStorage::VariantRecord', 2], ['file', 'Asset', 2]], drop: [2])
check 'blob used as variant AND original -> failure when missing', f.any?, f.inspect

f, w, = run({ 1 => img, 2 => 'corrupt' }, atts: [ORIG.call(1), ['image', 'ActiveStorage::VariantRecord', 2]], blobs_extra: { 2 => { size: 3 } })
check 'corrupt (present) variant -> failure', f.any?, [f, w].inspect

f, = run({ 1 => img }, atts: [ORIG.call(1)], blobs_extra: { 1 => { key: '../../etc/x' } }, drop: [1])
check 'malformed key -> failure', f.any? { |x| x.include?('malformed key') }, f.inspect

f, = run({ 1 => img }, atts: [ORIG.call(1)], blobs_extra: { 1 => { service: 'amazon' } })
check 'unexpected service -> failure', f.any? { |x| x.include?('unexpected service') }, f.inspect

f, = run({ 1 => img }, atts: [ORIG.call(1), ORIG.call(77)])
check 'attachment to a missing blob row -> failure', f.any? { |x| x.include?('missing blob id 77') }, f.inspect

f, w, = run({ 1 => img, 2 => 'unattached' }, atts: [ORIG.call(1)], drop: [2])
check 'unattached blob is not checked', f.empty?, f.inspect

rc, out, = run_main({ 1 => img }, atts: [ORIG.call(1)], att_hdr: nil)
check 'missing attachments section -> exit 2 (fail closed)', rc == 2 && out.include?('missing'), out
rc, out, = run_main({ 1 => img }, atts: [ORIG.call(1)],
                    blob_hdr: 'COPY public.active_storage_blobs (id, key, filename, content_type, metadata, service_name, byte_size, created_at) FROM stdin;')
check 'missing checksum column -> exit 2', rc == 2, out
rc, out, = run_main({}, atts: [])
check 'empty tables -> exit 0', rc.zero?, out

puts "SUMMARY: #{$pass}/#{$pass + $fail} passed"
exit($fail.zero? ? 0 : 1)
