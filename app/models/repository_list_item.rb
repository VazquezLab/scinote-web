# frozen_string_literal: true

class RepositoryListItem < ApplicationRecord
  has_many :repository_list_values, inverse_of: :repository_list_item, dependent: :destroy
  belongs_to :repository_column, inverse_of: :repository_list_items
  belongs_to :created_by, foreign_key: :created_by_id, class_name: 'User'
  belongs_to :last_modified_by, foreign_key: :last_modified_by_id, class_name: 'User'
  validate :validate_per_column_limit
  validates :data,
            presence: true,
            uniqueness: { scope: :repository_column_id },
            length: { maximum: Constants::TEXT_MAX_LENGTH }

  before_destroy :update_table_fiter_elements
  before_destroy :prune_from_column_tree

  private

  def validate_per_column_limit
    if repository_column &&
       repository_column.repository_list_items.size > Constants::REPOSITORY_LIST_ITEMS_PER_COLUMN
      errors.add(:base, :per_column_limit)
    end
  end

  # A deleted option leaves the column's nested menu too (fork): a dangling leaf would make every later edit of the column invalid.
  # Empty groups are dropped. Written without validation/callbacks: only the tree changes.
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

  def update_table_fiter_elements
    repository_column.repository_table_filter_elements.find_each do |filter_element|
      filter_element.parameters['item_ids']&.delete(id.to_s)
      filter_element.parameters['item_ids'].blank? ? filter_element.destroy! : filter_element.save!
    end
  end
end
