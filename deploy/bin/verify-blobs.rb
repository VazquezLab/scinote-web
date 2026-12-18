# frozen_string_literal: true

# Verify an Active Storage file tree (the backup mirror, or a restored data/storage) against a pg_dump of the primary database.
# Plain Ruby (no Rails), run inside the app image, which also provides pg_restore.
#
# Usage: ruby verify-blobs.rb --root DIR (--dump FILE | --copy-text FILE) [--failed-list FILE] [--summary FILE]
#   --dump       custom-format pg_dump of the primary DB; the manifest comes from its own COPY data (consistent with it by construction)
#   --copy-text  the same COPY text already extracted (tests)
#   --failed-list  writes NUL-separated paths (relative to --root, "k0k1/k2k3/key") of originals that are missing or differ, for one
#                  `rsync --checksum --from0 --files-from` repair by the caller
#   --summary    writes "blobs=N attachments=M" (the restore compares these with the restored database)
# Rules: every blob that has an attachment must exist at <root>/<k0k1>/<k2k3>/<key> with byte_size and the base64 MD5 checksum (a NULL
# checksum = size only). This includes derivatives (attachments of ActiveStorage::VariantRecord, ActiveStorage::Blob#preview_image): a
# restored variant record or preview attachment makes Rails treat the derivative as processed, so a missing file would stay broken after a
# restore; failures name them "derivative". Fails closed: a missing COPY section or column, an unexpected storage service, or a malformed
# key is a failure. Exit 0 = verified, 1 = failures, 2 = usage/manifest error.
require 'digest'
require 'open3'
require 'optparse'

module VerifyBlobs
  BLOB_COLS = %w[id key service_name byte_size checksum].freeze
  ATT_COLS = %w[name record_type blob_id].freeze
  KEY_RE = /\A[0-9a-z]{4,64}\z/

  class ManifestError < StandardError; end

  ESC = { 'b' => "\b", 'f' => "\f", 'n' => "\n", 'r' => "\r", 't' => "\t", 'v' => "\v", '\\' => '\\' }.freeze

  # One field of PostgreSQL COPY text format: \N = NULL; \b \f \n \r \t \v \\, \ooo (octal), \xhh (hex); any other \c = c.
  def self.decode(field)
    return nil if field == '\\N'
    return field unless field.include?('\\')

    field.b.gsub(/\\(x[0-9a-fA-F]{1,2}|[0-7]{1,3}|.)/mn) do
      m = Regexp.last_match(1)
      if m.start_with?('x') && m.length > 1 then m[1..].to_i(16).chr
      elsif m.match?(/\A[0-7]+\z/) then m.to_i(8).chr
      else ESC.fetch(m, m)
      end
    end.force_encoding(Encoding::UTF_8)
  end

  # { "table" => [ {col => value}, ... ] } for the COPY sections in the text
  def self.parse_copy(text)
    tables = {}
    cur = nil
    text.each_line(chomp: true) do |line|
      if cur
        if line == '\\.'
          cur = nil
          next
        end
        fields = line.split("\t", -1)
        raise ManifestError, "COPY row for #{cur[:table]} has #{fields.size} fields, expected #{cur[:cols].size}" if fields.size != cur[:cols].size

        tables[cur[:table]] << cur[:cols].zip(fields.map { |f| decode(f) }).to_h
      elsif (m = line.match(/\ACOPY (?:[\w"]+\.)?"?(\w+)"? \((.*)\) FROM stdin;\z/))
        cols = m[2].split(',').map { |c| c.strip.delete('"') }
        cur = { table: m[1], cols: cols }
        tables[m[1]] = []
      end
    end
    raise ManifestError, 'unterminated COPY section' if cur

    tables
  end

  def self.path_for(key) = "#{key[0, 2]}/#{key[2, 2]}/#{key}"

  # returns [failures, warnings, failed_paths, summary]
  def self.verify(text, root)
    tables = parse_copy(text)
    %w[active_storage_blobs active_storage_attachments].each do |t|
      raise ManifestError, "COPY section #{t} missing" unless tables.key?(t)
    end
    hdr = headers(text)
    { 'active_storage_blobs' => BLOB_COLS, 'active_storage_attachments' => ATT_COLS }.each do |t, need|
      missing = need - hdr.fetch(t)
      raise ManifestError, "COPY section #{t} lacks columns #{missing.join(', ')}" unless missing.empty?
    end
    blobs = tables['active_storage_blobs'].to_h { |r| [r['id'], r] }
    atts = tables['active_storage_attachments']
    by_blob = atts.group_by { |a| a['blob_id'] }
    failures = []
    warnings = []
    failed_paths = []
    by_blob.each do |blob_id, list|
      blob = blobs[blob_id]
      unless blob
        failures << "attachment(s) #{list.map { |a| a['name'] }.uniq.join(',')} point to missing blob id #{blob_id}"
        next
      end
      key = blob['key'].to_s
      unless KEY_RE.match?(key)
        failures << "blob #{blob_id}: malformed key #{key.inspect}"
        next
      end
      unless [nil, 'local'].include?(blob['service_name'])
        failures << "blob #{blob_id}: unexpected service #{blob['service_name'].inspect}"
        next
      end
      derivative = list.all? do |a|
        a['record_type'] == 'ActiveStorage::VariantRecord' || (a['record_type'] == 'ActiveStorage::Blob' && a['name'] == 'preview_image')
      end
      rel = path_for(key)
      file = File.join(root, rel)
      # the blob and its two shard directories must be real (no symlink: rsync and restic keep links, which would verify bytes elsewhere)
      linked = [File.join(root, key[0, 2]), File.join(root, key[0, 2], key[2, 2]), file].any? { |p| File.symlink?(p) }
      problem =
        if linked then 'symlink in its path'
        elsif !File.file?(file) then 'missing'
        elsif File.size(file) != Integer(blob['byte_size']) then "size #{File.size(file)} != #{blob['byte_size']}"
        elsif blob['checksum'] && Digest::MD5.file(file).base64digest != blob['checksum'] then 'checksum mismatch'
        end
      warnings << "blob #{blob_id} (#{key}): checksum NULL, size checked only" if problem.nil? && blob['checksum'].nil?
      next unless problem

      failures << "#{derivative ? 'derivative' : 'blob'} #{blob_id} (#{key}): #{problem}"
      failed_paths << rel
    end
    unattached = blobs.size - by_blob.keys.count { |id| blobs.key?(id) }
    summary = "blobs=#{blobs.size} attachments=#{atts.size}"
    [failures, warnings, failed_paths, summary, unattached]
  end

  def self.headers(text)
    text.scan(/^COPY (?:[\w"]+\.)?"?(\w+)"? \((.*)\) FROM stdin;$/).to_h { |t, cols| [t, cols.split(',').map { |c| c.strip.delete('"') }] }
  end

  def self.copy_text_from_dump(dump)
    out, err, st = Open3.capture3('pg_restore', '--data-only', '--file=-', '--table=active_storage_blobs',
                                  '--table=active_storage_attachments', dump)
    raise ManifestError, "pg_restore failed: #{err.strip}" unless st.success?

    out
  end

  def self.main(argv)
    opts = {}
    OptionParser.new do |o|
      o.on('--root DIR') { |v| opts[:root] = v }
      o.on('--dump FILE') { |v| opts[:dump] = v }
      o.on('--copy-text FILE') { |v| opts[:copy] = v }
      o.on('--failed-list FILE') { |v| opts[:failed] = v }
      o.on('--summary FILE') { |v| opts[:summary] = v }
    end.parse!(argv)
    unless opts[:root] && (opts[:dump].nil? ^ opts[:copy].nil?) && File.directory?(opts[:root])
      warn 'usage: verify-blobs.rb --root DIR (--dump FILE | --copy-text FILE) [--failed-list FILE] [--summary FILE]'
      return 2
    end
    text = opts[:copy] ? File.read(opts[:copy], encoding: 'UTF-8') : copy_text_from_dump(opts[:dump])
    failures, warnings, failed_paths, summary, unattached = verify(text, opts[:root])
    warnings.each { |w| puts "WARN #{w}" }
    failures.first(50).each { |f| puts "FAIL #{f}" }
    puts "FAIL ... and #{failures.size - 50} more" if failures.size > 50
    File.binwrite(opts[:failed], failed_paths.map { |p| "#{p}\0" }.join) if opts[:failed]
    File.write(opts[:summary], "#{summary}\n") if opts[:summary]
    puts "verify-blobs: #{summary} unattached=#{unattached} warnings=#{warnings.size} failures=#{failures.size}"
    failures.empty? ? 0 : 1
  rescue ManifestError, ArgumentError, TypeError => e
    warn "verify-blobs: MANIFEST ERROR: #{e.message}"
    2
  end
end

exit(VerifyBlobs.main(ARGV)) if $PROGRAM_NAME == __FILE__
