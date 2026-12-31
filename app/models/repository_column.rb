# frozen_string_literal: true
class RepositoryColumn < ApplicationRecord
  belongs_to :repository, class_name: 'RepositoryBase'
  belongs_to :repository_snapshot, foreign_key: :repository_id, optional: true
  belongs_to :created_by, foreign_key: :created_by_id, class_name: 'User'
  has_many :repository_cells, dependent: :destroy
  has_many :repository_rows, through: :repository_cells, dependent: :destroy
  has_many :repository_list_items, -> { order('data ASC') }, dependent: :destroy,
                                                             index_errors: true,
                                                             inverse_of: :repository_column
  has_many :repository_status_items, -> { order('status ASC') }, dependent: :destroy,
                                                                 index_errors: true,
                                                                 inverse_of: :repository_column
  has_many :repository_checklist_items, -> { order('data ASC') }, dependent: :destroy,
                                                                  index_errors: true,
                                                                  inverse_of: :repository_column
  has_many :repository_stock_unit_items, -> { order('data ASC') }, dependent: :destroy,
                                                                  index_errors: true,
                                                                  inverse_of: :repository_column
  has_many :repository_table_filter_elements, dependent: :destroy

  accepts_nested_attributes_for :repository_status_items, allow_destroy: true
  accepts_nested_attributes_for :repository_list_items, allow_destroy: true
  accepts_nested_attributes_for :repository_checklist_items, allow_destroy: true
  accepts_nested_attributes_for :repository_stock_unit_items, allow_destroy: true

  enum :data_type, Extends::REPOSITORY_DATA_TYPES

  store_accessor :metadata, %i(reminder_value reminder_unit reminder_message)
  # Column description (shown when hovering over the column name) and "wrap long values" (fork, owner 2026-12-29).
  store_accessor :metadata, %i(description wrap width)
  # Nested menu (`tree`: ordered groups of option labels) or open list (`open`: item editors may add options) for single-select list
  # columns (fork, owner 2026-12-30). A column has one or the other, never both.
  store_accessor :metadata, %i(tree open)
  # Ontology binding (fork, owner 2026-12-31): { "scope" => "anatomy" | "cell" }; the add-on's ontology.rb serves the terms and keeps the
  # CURIE of each option. Valid on single- and multi-select lists, like tree and open.
  store_accessor :metadata, %i(ontology)
  ONTOLOGY_SCOPES = %w(anatomy cell).freeze
  TREE_LABEL_MAX_LENGTH = 100
  TREE_OTHER_LABEL = 'Other'
  DESCRIPTION_MAX_LENGTH = 500
  WIDTH_RANGE = (60..1200) # minimum column width in px (owner 2026-12-30); nil = none

  validate :description_is_plain_text
  validate :width_in_range
  validate :tree_and_open_valid
  validate :ontology_valid
  before_validation :normalize_wrap
  before_validation :normalize_width
  before_validation :normalize_open
  before_validation :normalize_ontology

  validates :data_type, uniqueness: { if: :repository_stock_value?, scope: :repository_id }
  validates :data_type, uniqueness: { if: :repository_stock_consumption_value?, scope: :repository_id }

  validates :name,
            length: { maximum: Constants::NAME_MAX_LENGTH },
            uniqueness: { scope: :repository_id, case_sensitive: true }
  validates :name, :data_type, :repository, :created_by, presence: true


  after_update :clear_hidden_repository_cell_reminders

  before_destroy :nulify_stock_consumption

  scope :list_type, -> { where(data_type: 'RepositoryListValue') }
  scope :asset_type, -> { where(data_type: 'RepositoryAssetValue') }
  scope :status_type, -> { where(data_type: 'RepositoryStatusValue') }
  scope :checkbox_type, -> { where(data_type: 'RepositoryChecklistValue') }
  scope :stock_type, -> { where(data_type: 'RepositoryStockValue') }
  scope :stock_consumption_type, -> { where(data_type: 'RepositoryStockConsumptionValue') }

  # Writers send only the keys they manage (decimals, delimiter, …): MERGE them into the stored metadata so an edit of one setting
  # never wipes another (description, wrap, reminders, decimals). A key is removed only by sending it as nil.
  def metadata=(value)
    incoming = value.respond_to?(:to_unsafe_h) ? value.to_unsafe_h : (value || {}).to_h
    merged = (self[:metadata] || {}).to_h.merge(incoming.stringify_keys)
    super(merged.compact)
  end

  def self.name_like(query)
    where('repository_columns.name ILIKE ?', "%#{query}%")
  end

  # Add enum check method with underscores (eg repository_list_value)
  data_types.each do |k, _|
    define_method "#{k.underscore}?" do
      public_send "#{k}?"
    end
  end

  def importable?
    if data_type == 'RepositoryStockValue'
      RepositoryBase.stock_management_enabled?
    else
      Extends::REPOSITORY_IMPORTABLE_TYPES.include?(data_type.to_sym)
    end
  end

  def deep_dup
    new_column = super

    extra_method_name = "#{data_type.underscore}_deep_dup"
    __send__(extra_method_name, new_column) if respond_to?(extra_method_name, true)

    new_column
  end

  def snapshot!(repository_snapshot)
    column_snapshot = deep_dup
    column_snapshot.assign_attributes(
      repository: repository_snapshot,
      parent_id: id,
      created_at: created_at,
      updated_at: updated_at
    )
    column_snapshot.save!
    snapshot_stock_consumption!(repository_snapshot) if repository_stock_value?
    column_snapshot
  end

  def delimiter_char
    Constants::REPOSITORY_LIST_ITEMS_DELIMITERS_MAP[metadata['delimiter']&.to_sym] || "\n"
  end

  def items
    items_method_name = "#{data_type.chomp('Value').underscore}_items"
    items_method_name = 'repository_stock_unit_items' if data_type == 'RepositoryStockValue'
    __send__(items_method_name) if respond_to?(items_method_name, true)
  end

  private

  def description_is_plain_text
    return if description.nil?

    unless description.is_a?(String)
      errors.add(:description, :invalid)
      return
    end
    errors.add(:description, :too_long, count: DESCRIPTION_MAX_LENGTH) if description.length > DESCRIPTION_MAX_LENGTH
  end

  # Leaves of the tree (option labels), in tree order.
  def tree_leaves(groups = tree)
    Array(groups).flat_map { |g| g.is_a?(Hash) ? Array(g['items']) + tree_leaves(g['groups']) : [] }
  end

  def tree_and_open_valid
    return if tree.nil? && !open

    unless repository_list_value? || repository_checklist_value?
      errors.add(:metadata, 'a nested menu or open list is only for list columns (single- or multi-select)')
      return
    end
    errors.add(:metadata, 'a column cannot be both grouped and open') if !tree.nil? && open
    return if tree.nil?

    problem = tree_problem(tree, 1)
    return errors.add(:metadata, "tree: #{problem}") if problem

    leaves = tree_leaves
    errors.add(:metadata, 'tree: an option appears more than once') if leaves.uniq.size != leaves.size
    options = repository_checklist_value? ? repository_checklist_items : repository_list_items
    labels = options.reject(&:marked_for_destruction?).map(&:data)
    missing = leaves - labels
    errors.add(:metadata, "tree: not an option of this column: #{missing.first(3).join(', ')}") if missing.any?
  end

  def tree_problem(groups, depth)
    return 'must be a list of groups' unless groups.is_a?(Array)

    groups.each do |g|
      return 'each group needs a label and items' unless g.is_a?(Hash) && g['label'].is_a?(String) && g['label'].strip.present?
      return "group label too long: #{g['label'][0, 40]}" if g['label'].length > TREE_LABEL_MAX_LENGTH
      return "unknown key in group #{g['label']}" if (g.keys - %w(label items groups)).any?
      return "items of #{g['label']} must be a list of option labels" unless g['items'].nil? || (g['items'].is_a?(Array) && g['items'].all?(String))
      next if g['groups'].nil?
      return 'at most two levels of groups' if depth >= 2

      problem = tree_problem(g['groups'], depth + 1)
      return problem if problem
    end
    nil
  end

  def ontology_valid
    return if ontology.nil?

    unless repository_list_value? || repository_checklist_value?
      errors.add(:metadata, 'an ontology is only for list columns (single- or multi-select)')
      return
    end
    ok = ontology.is_a?(Hash) && (ontology.keys - %w(scope)).empty? && ONTOLOGY_SCOPES.include?(ontology['scope'])
    errors.add(:metadata, "ontology must be { scope: #{ONTOLOGY_SCOPES.join(' | ')} }") unless ok
  end

  # ontology: nil / "" removes the key; a Hash arrives with string keys.
  def normalize_ontology
    return unless metadata.key?('ontology')

    value = metadata['ontology']
    if value.blank?
      metadata.delete('ontology')
    elsif value.respond_to?(:to_unsafe_h)
      metadata['ontology'] = value.to_unsafe_h.stringify_keys
    elsif value.is_a?(Hash)
      metadata['ontology'] = value.stringify_keys
    end
  end

  # Stored as a real boolean; false/"" clears it. tree: nil / open: nil remove the keys (a store accessor writes nil, it never deletes).
  def normalize_open
    metadata.delete('tree') if metadata.key?('tree') && tree.nil?
    metadata.delete('open') if metadata.key?('open') && open.nil?
    return if open.nil?

    if ActiveModel::Type::Boolean.new.cast(open)
      self.open = true
    else
      metadata.delete('open')
    end
  end

  def width_in_range
    return if width.nil?

    errors.add(:width, :inclusion) unless width.is_a?(Integer) && WIDTH_RANGE.cover?(width)
  end

  # Stored as an Integer (forms send "400"); "" clears it; anything else stays as sent so the validation refuses it.
  def normalize_width
    return if width.nil? || width.is_a?(Integer)

    raw = width.to_s.strip
    if raw.empty?
      metadata.delete('width')
    elsif raw.match?(/\A\d+\z/)
      self.width = raw.to_i
    end
  end

  # Stored as a real boolean (forms send "true"/"1"/"false"); absent stays absent.
  def normalize_wrap
    return if wrap.nil?

    self.wrap = ActiveModel::Type::Boolean.new.cast(wrap) ? true : false
  end

  def repository_list_value_deep_dup(new_column)
    repository_list_items.each do |item|
      new_column.repository_list_items << item.deep_dup
    end
  end

  def repository_checklist_value_deep_dup(new_column)
    repository_checklist_items.each do |item|
      new_column.repository_checklist_items << item.deep_dup
    end
  end

  def repository_status_value_deep_dup(new_column)
    repository_status_items.each do |item|
      new_column.repository_status_items << item.deep_dup
    end
  end

  def repository_stock_value_deep_dup(new_column)
    repository_stock_unit_items.each do |item|
      new_column.repository_stock_unit_items << item.deep_dup
    end
  end

  def snapshot_stock_consumption!(repository_snapshot)
    column_snapshot = deep_dup
    column_snapshot.assign_attributes(
      name: I18n.t('repositories.table.row_consumption'),
      repository_snapshot: repository_snapshot,
      data_type: 'RepositoryStockConsumptionValue',
      parent_id: nil
    )
    column_snapshot.save!
  end

  def clear_hidden_repository_cell_reminders
    return unless reminder_value_changed? || reminder_unit_changed?

    HiddenRepositoryCellReminder.joins(repository_cell: :repository_column)
                                .where(repository_columns: { id: id })
                                .delete_all
  end

  def nulify_stock_consumption
    if data_type == 'RepositoryStockValue'
      MyModuleRepositoryRow.where(repository_row_id: repository.repository_rows.select(:id))
                           .where.not(stock_consumption: nil)
                           .update_all(stock_consumption: nil)
    end
  end
end
