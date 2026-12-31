# frozen_string_literal: true

# An option (list or checklist item) of a column with a nested menu (fork): deleting it removes it from the column's `tree` too, so a
# dangling leaf never makes later edits of the column invalid. Empty groups are dropped. Only the tree changes (no validation/callbacks).
module TreePrunedOption
  extend ActiveSupport::Concern

  included do
    before_destroy :prune_from_column_tree
  end

  private

  def prune_from_column_tree
    column = repository_column
    return if column.nil? || column.tree.blank?

    prune = lambda do |groups|
      Array(groups).filter_map do |g|
        items = Array(g['items']) - [data]
        sub = g['groups'] ? prune.call(g['groups']) : nil
        next if items.empty? && sub.blank?

        g.merge('items' => items).tap { |h| sub.present? ? h['groups'] = sub : h.delete('groups') }
      end
    end
    pruned = prune.call(column.tree)
    metadata = column.read_attribute(:metadata).to_h
    pruned.empty? ? metadata.delete('tree') : metadata['tree'] = pruned
    column.update_columns(metadata: metadata)
  end
end
