# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # One room: a name and an uploaded picture (served only through FloorMapController#image).
  class FloorPlan < ::ApplicationRecord
    self.table_name = 'obt_floor_plans'

    has_one_attached :image
    has_many :markers, class_name: 'OpenbenchTaskLayout::FloorMarker', inverse_of: :floor_plan, dependent: :delete_all

    validates :name, presence: true, length: { maximum: 60 }

    scope :of_team, ->(team) { where(team_id: team.id).order(:position, :id) }
  end
end
