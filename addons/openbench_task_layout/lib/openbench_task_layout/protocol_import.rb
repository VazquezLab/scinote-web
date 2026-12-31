# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require 'cgi'
require 'securerandom'

module OpenbenchTaskLayout
  # "Import from document": a protocol template draft from Markdown, Word (.docx) or PDF (protocol_imports_controller.rb).
  # Stateless and deterministic: `build` parses the upload into a Draft (used by the preview, writes nothing) and `Writer`
  # stores exactly that. A parser yields a flat list of nodes; Splitter turns them into steps and blocks.
  #
  # Nodes: { t: :para, html:, plain:, images: } | :heading (+ level:) | :code | { t: :quote, nodes: } |
  #        { t: :list, ordered:, start:, items: [{ task:, nodes: }] } | { t: :table, rows: [[String]] }
  module ProtocolImport
    MAX_DOCUMENT = 10 * 1024 * 1024
    MAX_UPLOADS = 100
    MAX_STEPS = 200
    MAX_TABLES = 100
    MAX_ROWS = 500
    MAX_COLUMNS = 50
    MAX_BLOCKS = 2_000
    MAX_CHECKLIST_ITEMS = 2_000
    RULES = %w(auto headings numbered single).freeze
    EXTENSIONS = { '.md' => :markdown, '.markdown' => :markdown, '.docx' => :docx, '.pdf' => :pdf }.freeze

    # A document that cannot be imported; the message is shown to the user.
    class Refused < StandardError; end

    # title, description (HTML), steps [{ name:, blocks: }], images (Images), warnings
    Draft = Struct.new(:title, :description, :steps, :images, :warnings)

    # Visible text and markup that core would act on (image tokens, base64 extraction, smart annotations) is broken apart
    # with a zero-width space. Applied to whole HTML strings before the importer's own <img> tags exist.
    def self.neutralise(text)
      text.to_s.gsub(/(data-mce-token)(?=\s*=)/i, "\\1\u200B").gsub(/(data:)(?=image)/i, "\\1\u200B").gsub(/\[(?=[#@])/, "[\u200B")
    end

    def self.escape(text) = CGI.escapeHTML(text.to_s)

    def self.clean_name(text, default)
      name = neutralise(text.to_s.gsub(/[[:space:]]+/, ' ').strip)
      name.empty? ? default : name[0, ::Constants::NAME_MAX_LENGTH].strip
    end

    # document, uploads: objects with original_filename and tempfile (Rack / ActionDispatch uploads)
    def self.build(document, uploads, rule)
      rule = 'auto' unless RULES.include?(rule.to_s)
      name = utf8_name(document.original_filename)
      kind = EXTENSIONS[File.extname(name).downcase]
      raise Refused, 'Choose a Markdown (.md), Word (.docx) or PDF (.pdf) document.' unless kind

      size = document.tempfile.size
      raise Refused, 'The document is empty.' if size.zero?
      raise Refused, 'The document is larger than 10 MB.' if size > MAX_DOCUMENT
      raise Refused, "Attach at most #{MAX_UPLOADS} image files." if uploads.size > MAX_UPLOADS

      warnings = []
      images = Images.new(uploads.map { |u| [utf8_name(u.original_filename), u.tempfile.path] })
      parser = { markdown: Markdown, docx: Docx, pdf: Pdf }.fetch(kind)
      nodes = parser.parse(document.tempfile.path, images, warnings)
      draft = Splitter.new(nodes, images, warnings, rule, File.basename(name, '.*')).call
      images.warnings.each { |w| warnings << w }
      warnings.uniq!
      draft
    end

    def self.utf8_name(name)
      File.basename(name.to_s.dup.force_encoding(Encoding::UTF_8).scrub.delete("\0").tr('\\', '/')).unicode_normalize(:nfc)
    end
  end
end

%w(images markdown docx pdf formulas splitter writer).each { |file| require_relative "protocol_import/#{file}" }
