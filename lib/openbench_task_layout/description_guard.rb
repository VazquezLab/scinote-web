# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # ONE writer for task descriptions while collaborative Notes are enabled: an UPDATE that changes an existing task's description is
  # invalid unless it is made by the add-on's own commit (OpenbenchTaskLayout.with_note_writer). This single choke point covers every core
  # path found (MyModulesController#update and #update_description, API v1 tasks#update). The validation fails BEFORE
  # update_description's TinyMceAsset.update_images runs, so no attachment is deleted. New records (creation, duplication, templates)
  # are not affected.
  module DescriptionGuard
    extend ActiveSupport::Concern

    included do
      validate :obt_single_note_writer, on: :update
    end

    private

    def obt_single_note_writer
      return unless OpenbenchTaskLayout.collab_notes_enabled? && will_save_change_to_description?
      return if OpenbenchTaskLayout.note_writer?

      errors.add(:description, 'is edited in the collaborative Notes pane')
    end
  end

  # Cutover flag: the collaborative pane AND the write guard switch together (OBT_COLLAB_NOTES=off restores core's own Notes editing).
  def self.collab_notes_enabled? = ENV.fetch('OBT_COLLAB_NOTES', 'on') != 'off'

  def self.note_writer? = ActiveSupport::IsolatedExecutionState[:obt_note_writer] == true

  def self.with_note_writer
    previous = ActiveSupport::IsolatedExecutionState[:obt_note_writer]
    ActiveSupport::IsolatedExecutionState[:obt_note_writer] = true
    yield
  ensure
    ActiveSupport::IsolatedExecutionState[:obt_note_writer] = previous
  end
end
