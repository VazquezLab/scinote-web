# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # One removed item link (lib/openbench_task_layout/link_history.rb). Append-only: a saved row cannot be updated or destroyed.
  # kind 'assignment': item_id was assigned to task_id (task_deleted: it went because the task was deleted).
  # kind 'result_discarded': who deleted result removed_id (rewritten if it is restored and deleted again). kind 'parent_child': item_id was the parent of child_item_id.
  class LinkHistory < ::ApplicationRecord
    self.table_name = 'obt_link_history'

    def readonly? = persisted?
  end
end
