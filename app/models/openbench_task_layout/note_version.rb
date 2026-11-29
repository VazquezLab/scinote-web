# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # A preserved earlier form of a task's note: the original HTML/markdown before conversion, or a description changed outside the editor.
  class NoteVersion < ::ApplicationRecord
    self.table_name = 'obt_note_versions'
    KINDS = %w(original_html original_markdown external checkpoint before_restore).freeze
    RESTORABLE_KINDS = %w(checkpoint before_restore).freeze
    LABELS = { 'checkpoint' => 'Periodic snapshot', 'original_html' => 'Before conversion to the new editor',
               'original_markdown' => 'Before conversion (original Markdown notes)', 'external' => 'Changed outside the editor',
               'before_restore' => 'Before restoring a version' }.freeze
    CHECKPOINT_EVERY = 10.minutes
    KEEP_LATEST = 50
    belongs_to :my_module, class_name: '::MyModule'
    validates :kind, inclusion: { in: KINDS }

    def label = LABELS.fetch(kind, kind)

    # restorable = a kind we restore AND a stored Yjs state to rebuild the document from (never re-parsed from HTML)
    def restorable? = RESTORABLE_KINDS.include?(kind) && ydoc.present?

    # A periodic snapshot of the committed note, at most every CHECKPOINT_EVERY, taken inside the commit's transaction.
    # Retention: the latest KEEP_LATEST snapshots, plus the latest snapshot of every older calendar day.
    def self.checkpoint!(task, html, generation, ydoc = nil)
      last = where(my_module_id: task.id, kind: 'checkpoint').order(created_at: :desc).first
      return if last && last.created_at > CHECKPOINT_EVERY.ago

      create!(my_module: task, kind: 'checkpoint', content: html, generation: generation, ydoc: ydoc, created_at: Time.current)
      older = where(my_module_id: task.id, kind: 'checkpoint').order(created_at: :desc).offset(KEEP_LATEST).to_a
      keep_per_day = older.group_by { |v| v.created_at.to_date }.transform_values(&:first).values.map(&:id)
      where(id: older.map(&:id) - keep_per_day).delete_all
    end
  end
end
