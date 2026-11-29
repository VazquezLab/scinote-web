# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Renders stored note HTML (current description, archived versions) the way SciNote displays a task description, with the add-on's
  # image rule: ONLY an image owned by THIS task (by token) is shown; every other image (foreign/unknown token, or a plain stored src)
  # becomes a placeholder, so viewing a stored note never makes the browser request a stored URL. Smart annotations (@mentions) are rendered by core with its own permission checks for the viewing user.
  module NoteRenderer
    PLACEHOLDER_CLASS = 'obt-img obt-img--missing'

    def self.render(html, task, view)
      doc = Nokogiri::HTML::DocumentFragment.parse(view.sanitize_input(html.to_s).to_str)
      tokens = doc.css('img[data-mce-token]').filter_map { |img| img['data-mce-token'] }
      ids = tokens.to_h { |t| [t, (Base62.decode(t) rescue nil)] }
      assets = task.tiny_mce_assets.where(id: ids.values.compact).index_by(&:id)
      doc.css('img').each do |img|
        asset = img['data-mce-token'] && assets[ids[img['data-mce-token']]]
        if asset&.image&.attached?
          img['src'] = Rails.application.routes.url_helpers.rails_blob_path(asset.image, disposition: 'inline', only_path: true)
          img['class'] = 'img-responsive'
        else
          img['src'] = ''
          img['class'] = PLACEHOLDER_CLASS
          img['alt'] = 'Image unavailable'
        end
      end
      view.custom_auto_link(doc.to_html, simple_format: false, tags: %w(img), team: task.team).to_str
    end
  end
end
