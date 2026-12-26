# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # One removed item link (lib/openbench_task_layout/link_history.rb). Append-only: a saved row cannot be updated or destroyed.
  # kind 'assignment': item_id was assigned to task_id. kind 'parent_child': item_id was the parent of child_item_id.
  class LinkHistory < ::ApplicationRecord
    self.table_name = 'obt_link_history'

    def readonly? = persisted?
  end
end
