# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # One line "this text mentions this item". Written by lib/openbench_task_layout/item_mentions.rb only (bulk SQL); no route, form or
  # REST resource changes it, and a loaded or new record cannot be saved or destroyed.
  # removed_at: the mention was taken out of a text that still exists. deleted_at: the text itself is gone (or the Notes were emptied).
  class ItemMention < ::ApplicationRecord
    self.table_name = 'obt_item_mentions'

    scope :open, -> { where(removed_at: nil, deleted_at: nil) }

    def readonly? = true
    def delete = raise(ActiveRecord::ReadOnlyRecord, 'the record of mentions is written automatically')
  end
end
