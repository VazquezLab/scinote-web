# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # The PI's own research notes about one member's work: goals for the year, research development goals, 1-on-1 meetings
  # (owner 2026-12-30: never academic records, nothing confidential). Shown on the PI view only (pi_notes_controller.rb);
  # deliberately not part of search, activities, notifications, exports or the API. lock_version guards against two edits.
  class PiNote < ::ApplicationRecord
    self.table_name = 'obt_pi_notes'

    BODY_LIMIT = 20_000
    KIND_NAMES = { 'research_goals' => 'Research goals', 'development_goals' => 'Research development goals', 'meeting' => '1-on-1 meeting' }.freeze

    enum :kind, { research_goals: 0, development_goals: 1, meeting: 2 }, validate: true

    validates :team_id, :member_id, :note_date, presence: true
    validates :body, presence: true, length: { maximum: BODY_LIMIT }
  end
end
