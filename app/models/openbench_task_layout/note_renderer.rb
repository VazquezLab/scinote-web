# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Renders stored note HTML (current description, archived versions) the way SciNote displays a task description, with the add-on's
  # image rule: ONLY an image owned by THIS task (by token) is shown; every other image (foreign/unknown token, or a plain stored src)
  # becomes a placeholder, so viewing a stored note never makes the browser request a stored URL. Smart annotations (@mentions) are rendered by core with its own permission checks for the viewing user.
  module NoteRenderer
    PLACEHOLDER_CLASS = 'obt-img obt-img--missing'
    PLACEHOLDER_TEXT = 'Image unavailable'

    # Formats a browser cannot show from the original upload. TIFF (not decodable by Chromium/Firefox) is shown as a bounded PNG made by
    # core's image pipeline (vips). SVG cannot be: Rails serves it as a download on purpose (script in an SVG on this origin = XSS), and
    # Rails/image_processing block libvips' untrusted loaders - svgload included - so no server-side PNG either; it gets the placeholder.
    # Every other format keeps the original file.
    RASTERIZE = %w(image/tiff).freeze
    UNSHOWABLE = %w(image/svg+xml).freeze
    PREVIEW = { resize_to_limit: Constants::LARGE_PIC_FORMAT, format: :png }.freeze   # 800x600, only shrinks

    # The URL path a browser can show for a task image (attached ActiveStorage attachment), or nil (placeholder).
    def self.image_path(attachment)
      helpers = Rails.application.routes.url_helpers
      type = attachment.blob.content_type
      return nil if UNSHOWABLE.include?(type)
      return helpers.rails_blob_path(attachment, disposition: 'inline', only_path: true) unless RASTERIZE.include?(type)
      return nil unless attachment.blob.variable?

      helpers.rails_representation_path(attachment.variant(PREVIEW), only_path: true)
    end

    def self.render(html, task, view)
      doc = Nokogiri::HTML::DocumentFragment.parse(view.sanitize_input(html.to_s).to_str)
      tokens = doc.css('img[data-mce-token]').filter_map { |img| img['data-mce-token'] }
      ids = tokens.to_h { |t| [t, (Base62.decode(t) rescue nil)] }
      assets = task.tiny_mce_assets.where(id: ids.values.compact).index_by(&:id)
      doc.css('img').each do |img|
        asset = img['data-mce-token'] && assets[ids[img['data-mce-token']]]
        path = asset&.image&.attached? && image_path(asset.image)
        if path
          img['src'] = path
          img['class'] = 'img-responsive'
        else   # a text box, not an empty <img>: its label is never clipped to the image's dimensions
          img.replace(doc.document.create_element('span', PLACEHOLDER_TEXT, class: PLACEHOLDER_CLASS, title: PLACEHOLDER_TEXT))
        end
      end
      view.custom_auto_link(doc.to_html, simple_format: false, tags: %w(img), team: task.team).to_str
    end
  end
end
