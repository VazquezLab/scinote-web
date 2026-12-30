# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # The lab manager's daily summary of items overdue in the mail-in box (holding_box.rb). A plain mail to OBT_LAB_MANAGER_EMAIL (not a
  # notification setting). Built when the job runs: items taken out of the box since the run are left out, and nothing is sent if none
  # is left.
  class HoldingBoxMailer < ::ActionMailer::Base
    SUBJECT = 'Holding box: confirm that this is banked and discard immediately after'
    default from: -> { ENV.fetch('MAIL_FROM', nil) }, reply_to: -> { ENV.fetch('MAIL_REPLYTO', nil) }

    # box_id: the box the run looked at (the worker that sends the mail may not have OBT_HOLDING_BOX in its environment).
    def overdue_summary(address, date, box_id)
      today = Date.iso8601(date)
      box = ::StorageLocation.kept.find_by(id: box_id)
      rows = box ? HoldingBox.overdue(box, today) : []
      return if rows.empty?

      esc = ->(text) { ERB::Util.html_escape(text.to_s) }
      items = rows.map do |placement, age|
        item = placement.repository_row
        url = HoldingBox.absolute(Rails.application.routes.url_helpers.repository_path(item.repository_id, landing_page: true, row_id: item.id))
        by = placement.created_by ? ItemOwner.label(placement.created_by) : 'Unknown'
        "<li><a href=\"#{esc.call(url)}\">#{esc.call(item.name)} (#{esc.call(item.code)})</a>, #{esc.call(item.repository.name)}: " \
          "placed #{HoldingBox.start_date(placement).iso8601} by #{esc.call(by)}, #{age} days in the box</li>"
      end
      html = "<p>#{rows.size} #{rows.size == 1 ? 'item has' : 'items have'} been in the mail-in box (#{esc.call(box.name)}) for more " \
             "than #{HoldingBox::LIMIT} days on #{today.iso8601}. Confirm that each is banked (glycerol stock / plasmid prep in SciNote) " \
             "and discard it immediately after; then take it out of the box in SciNote.</p><ul>#{items.join}</ul>"
      mail(to: address, subject: SUBJECT) { |format| format.html { render html: html.html_safe } } # rubocop:disable Rails/OutputSafety (escaped above)
    end
  end
end
