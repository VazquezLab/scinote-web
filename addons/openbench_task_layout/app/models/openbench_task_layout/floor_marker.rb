# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # A rectangle on a floor plan (x, y, w, h as fractions 0..1 of the picture) for one storage location / box or equipment item.
  class FloorMarker < ::ApplicationRecord
    self.table_name = 'obt_floor_markers'

    belongs_to :floor_plan, class_name: 'OpenbenchTaskLayout::FloorPlan', inverse_of: :markers

    validates :x, :y, numericality: { greater_than_or_equal_to: 0, less_than: 1 }
    validates :w, :h, numericality: { greater_than: 0, less_than_or_equal_to: 1 }
    validates :color, inclusion: { in: ItemSearch::Locations::COLOURS }, allow_nil: true
    validates :storage_location_id, uniqueness: { message: 'is already marked on a floor plan' }, allow_nil: true
    validates :repository_row_id, uniqueness: { message: 'is already marked on a floor plan' }, allow_nil: true
    validate :one_target
    validate :inside_the_picture

    private

    def one_target
      errors.add(:base, 'Choose one storage location or one equipment item') unless [storage_location_id, repository_row_id].compact.size == 1
    end

    def inside_the_picture
      return unless [x, y, w, h].all?

      errors.add(:base, 'The rectangle must be inside the picture') if x + w > 1.000001 || y + h > 1.000001
    end
  end
end
