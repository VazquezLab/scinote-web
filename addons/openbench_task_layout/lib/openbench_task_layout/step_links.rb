# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Notes <-> protocol step links. A link in Notes is an ordinary link "#obt-step-<uid>"; the uid belongs to the step
  # (obt_step_anchors) and follows its copies (task copy, save to / load from a repository protocol).
  module StepLinks
    HREF = '#obt-step-'

    # Step#duplicate: the copy keeps the uid, unless an active step of the destination already has it (then it gets its own, on
    # demand). Wrapped by alias rather than prepend: core specs stub duplicate with any_instance, which prepend does not allow.
    module Duplicate
      def self.included(step_class)
        step_class.alias_method :duplicate_without_obt_anchor, :duplicate
        step_class.define_method(:duplicate) do |protocol, *args, **options|
          ::ActiveRecord::Base.transaction do
            copy = duplicate_without_obt_anchor(protocol, *args, **options)
            StepLinks.keep_uid(self, copy, protocol)
            copy
          end
        end
      end
    end

    def self.keep_uid(step, copy, protocol)
      uid = StepAnchor.uid_for(step)
      taken = StepAnchor.where(uid: uid, step_id: protocol.steps.active.select(:id)).where.not(step_id: copy.id)
      StepAnchor.uid_for(copy, uid) unless taken.exists?
    end

    def self.install!
      ::Step.include(Duplicate) unless ::Step < Duplicate
    end

    # uid => names of the headings above the Notes links to it, from the saved Notes ('' = above the first heading)
    def self.backlinks(html)
      found = Hash.new { |h, k| h[k] = [] }
      heading = ''
      Nokogiri::HTML5(html.to_s).xpath('//*[self::h1 or self::h2 or self::h3 or self::h4 or self::h5 or self::h6 or self::a]').each do |node|
        if node.name == 'a'
          href = node['href'].to_s
          found[href.delete_prefix(HREF)] |= [heading] if href.start_with?(HREF)
        else
          heading = node.text.strip
        end
      end
      found
    end
  end
end
