# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Markdown source of a task's Notes. `revision` is bumped on every save (optimistic concurrency).
  # The rendered, sanitized HTML is mirrored into my_modules.description so SciNote's own views,
  # search and exports keep working.
  class TaskNote < ::ApplicationRecord
    self.table_name = 'obt_task_notes'

    belongs_to :my_module, class_name: '::MyModule'
    belongs_to :updated_by, class_name: '::User', optional: true

    validates :markdown, length: { maximum: ::Constants::RICH_TEXT_MAX_LENGTH }
  end
end
