# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# SYNTHETIC documents for protocol_import_spec.rb, built in memory (invented text).
module ObtImportFixture
  W = 'xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" ' \
      'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" ' \
      'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" ' \
      'xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" ' \
      'xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture" ' \
      'xmlns:m="http://schemas.openxmlformats.org/officeDocument/2006/math"'

  module_function

  def png(width = 24, height = 12) = Vips::Image.black(width, height).pngsave_buffer

  def upload(name, data, type = 'application/octet-stream')
    file = Tempfile.new(['obt-import', File.extname(name)], binmode: true)
    file.write(data)
    file.rewind
    Rack::Test::UploadedFile.new(file.path, type, true, original_filename: name)
  end

  def zip(entries)
    Zip::OutputStream.write_buffer do |out|
      entries.each do |name, data|
        out.put_next_entry(name)
        out.write(data)
      end
    end.string
  end

  def run(text, format = '') = %(<w:r><w:rPr>#{format}</w:rPr><w:t xml:space="preserve">#{CGI.escapeHTML(text)}</w:t></w:r>)

  def para(content, style: nil, num: nil, level: 0)
    pr = +''
    pr << %(<w:pStyle w:val="#{style}"/>) if style
    pr << %(<w:numPr><w:ilvl w:val="#{level}"/><w:numId w:val="#{num}"/></w:numPr>) if num
    "<w:p><w:pPr>#{pr}</w:pPr>#{content}</w:p>"
  end

  def cell(text, props = '') = "<w:tc><w:tcPr>#{props}</w:tcPr>#{para(run(text))}</w:tc>"

  def picture(rel, alt, crop: '', link: false)
    %(<w:r><w:drawing><wp:inline><wp:docPr id="1" name="p" descr="#{alt}"/><a:graphic><a:graphicData uri="pic">) +
      %(<pic:pic><pic:blipFill><a:blip r:#{link ? 'link' : 'embed'}="#{rel}"/>#{crop}</pic:blipFill></pic:pic>) +
      '</a:graphicData></a:graphic></wp:inline></w:drawing></w:r>'
  end

  def docx(body, rels: '', extra: {}, document: nil)
    styles = %(<w:styles #{W}><w:style w:styleId="Title"><w:name w:val="Title"/></w:style>) +
             %(<w:style w:styleId="H1"><w:name w:val="heading 1"/></w:style></w:styles>)
    numbering = %(<w:numbering #{W}><w:abstractNum w:abstractNumId="0"><w:lvl w:ilvl="0"><w:numFmt w:val="decimal"/></w:lvl>) +
                %(<w:lvl w:ilvl="1"><w:numFmt w:val="bullet"/></w:lvl></w:abstractNum>) +
                %(<w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num></w:numbering>)
    zip({ 'word/document.xml' => document || "<w:document #{W}><w:body>#{body}</w:body></w:document>",
          'word/styles.xml' => styles, 'word/numbering.xml' => numbering,
          'word/_rels/document.xml.rels' => %(<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">#{rels}</Relationships>) }
        .merge(extra))
  end

  def rel(id, target, external: false)
    %(<Relationship Id="#{id}" Type="x" Target="#{target}"#{' TargetMode="External"' if external}/>)
  end

  # pages: [[line, ...]]; image: a 1x1 picture on the first page
  def pdf(pages, image: false)
    objects = ['<< /Type /Catalog /Pages 2 0 R >>', nil, '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
               "<< /Type /XObject /Subtype /Image /Width 1 /Height 1 /ColorSpace /DeviceGray /BitsPerComponent 8 /Length 1 >>\nstream\n0\nendstream"]
    kids = pages.each_with_index.map do |lines, index|
      text = lines.each_with_index.map do |line, i|
        "BT /F 12 Tf 50 #{750 - (i * 16)} Td (#{line.gsub(/[()\\]/) { "\\#{_1}" }}) Tj ET\n"
      end.join
      text << "q 10 0 0 10 50 50 cm /I Do Q\n" if image && index.zero?
      objects << "<< /Length #{text.bytesize} >>\nstream\n#{text}endstream"
      objects << "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents #{objects.size} 0 R " \
                 '/Resources << /Font << /F 3 0 R >> /XObject << /I 4 0 R >> >> >>'
      "#{objects.size} 0 R"
    end
    objects[1] = "<< /Type /Pages /Kids [#{kids.join(' ')}] /Count #{kids.size} >>"
    out = "%PDF-1.4\n".b
    offsets = objects.each_with_index.map do |object, i|
      at = out.bytesize
      out << "#{i + 1} 0 obj\n#{object}\nendobj\n".b
      at
    end
    xref = out.bytesize
    out << "xref\n0 #{objects.size + 1}\n0000000000 65535 f \n" << offsets.map { |o| format("%010d 00000 n \n", o) }.join
    out << "trailer\n<< /Size #{objects.size + 1} /Root 1 0 R >>\nstartxref\n#{xref}\n%%EOF\n"
  end
end
