# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require_relative 'matcher'

module OpenbenchTaskLayout
  module ItemSearch
    # The active items of the given inventories with what the search page shows and searches, loaded in a fixed number of queries.
    # The CALLER chooses the inventories the user may read (MentionAdapter.eligible_repository_ids) and passes the locations they
    # may read (FloorMap::Locations); nothing here checks permissions.
    class Catalog
      Item = Struct.new(:id, :name, :code, :repository_id, :path, :stock, :placements, :document, keyword_init: true)
      Stock = Struct.new(:amount, :unit, keyword_init: true)
      Placement = Struct.new(:location_id, :slot, keyword_init: true)

      def self.category_column = ENV.fetch('OBT_CATEGORY_COLUMN', 'Category').strip.downcase
      def self.keywords_column = 'keywords'

      attr_reader :items, :inventories

      def initialize(repository_ids, locations)
        @locations = locations
        @inventories = ::Repository.where(id: repository_ids).order(:name, :id).pluck(:id, :name).to_h
        @items = load_items
      end

      private

      def load_items
        rows = ::RepositoryRow.active.where(repository_id: @inventories.keys).pluck(:id, :repository_id, :name)
        return [] if rows.empty?

        @repo_of = rows.to_h { |id, repo, _| [id, repo] }
        columns = ::RepositoryColumn.where(repository_id: @inventories.keys)
        categories = columns.select { |c| c.RepositoryListValue? && c.name.strip.downcase == self.class.category_column }
                            .index_by(&:repository_id)
        @category_ids = categories.values.map(&:id)
        @paths = categories.values.to_h { |c| [c.id, tree_paths(c.tree)] }
        @keyword_ids = columns.select { |c| c.RepositoryTextValue? && c.name.strip.downcase == self.class.keywords_column }.map(&:id)
        load_values
        parents = lot_parents
        placements = load_placements

        rows.map do |id, repo, name|
          parent = parents[id]
          path = @category[id] || @category[parent] || []
          keywords = @keywords[id].presence || @keywords[parent] || []
          code = "#{::RepositoryRow::ID_PREFIX}#{id}"
          Item.new(id: id, name: name, code: code, repository_id: repo, path: path, stock: @stock[id],
                   placements: placements.fetch(id, []),
                   document: Document.cached(id: id, name: name, code: code, path: path, texts: @texts.fetch(id, []) + keywords))
        end
      end

      # option label -> [group label, ..., option label]
      def tree_paths(groups, above = [], out = {})
        Array(groups).each do |group|
          next unless group.is_a?(Hash)

          here = above + [group['label'].to_s]
          Array(group['items']).each { |item| out[item.to_s] = here + [item.to_s] }
          tree_paths(group['groups'], here, out)
        end
        out
      end

      def cells(type, joins)
        ::RepositoryCell.where(repository_row_id: @repo_of.keys, value_type: type).joins(joins)
      end

      def load_values
        @texts = Hash.new { |h, k| h[k] = [] }
        @keywords = Hash.new { |h, k| h[k] = [] }
        @category = {}
        @stock = {}
        cells('RepositoryListValue',
              'JOIN repository_list_values v ON v.id = repository_cells.value_id ' \
              'JOIN repository_list_items i ON i.id = v.repository_list_item_id')
          .pluck(:repository_row_id, :repository_column_id, Arel.sql('i.data')).each do |row, column, label|
          if @category_ids.include?(column)
            @category[row] = @paths[column][label] || [label]
          else
            @texts[row] << label
          end
        end
        cells('RepositoryChecklistValue',
              'JOIN repository_checklist_items_values l ON l.repository_checklist_value_id = repository_cells.value_id ' \
              'JOIN repository_checklist_items i ON i.id = l.repository_checklist_item_id')
          .pluck(:repository_row_id, Arel.sql('i.data')).each { |row, label| @texts[row] << label }
        cells('RepositoryTextValue', 'JOIN repository_text_values v ON v.id = repository_cells.value_id')
          .pluck(:repository_row_id, :repository_column_id, Arel.sql('v.data')).each do |row, column, text|
          (@keyword_ids.include?(column) ? @keywords : @texts)[row] << text
        end
        cells('RepositoryStockValue',
              'JOIN repository_stock_values v ON v.id = repository_cells.value_id ' \
              'LEFT JOIN repository_stock_unit_items u ON u.id = v.repository_stock_unit_item_id')
          .pluck(:repository_row_id, Arel.sql('v.amount'), Arel.sql('u.data'))
          .each { |row, amount, unit| @stock[row] = Stock.new(amount: amount, unit: unit) }
      end

      # A lot with a blank category or blank keywords takes them from ONE parent in the same inventory: the oldest (lowest id)
      # one that has a category, else the oldest.
      def lot_parents
        ::RepositoryRowConnection.where(child_id: @repo_of.keys).order(:parent_id).pluck(:child_id, :parent_id)
                                 .select { |child, parent| @repo_of[parent] == @repo_of[child] }
                                 .group_by(&:first)
                                 .transform_values { |pairs| (pairs.find { |_, p| @category[p] } || pairs.first).last }
      end

      def load_placements
        return {} unless @locations.enabled?

        ::StorageLocationRepositoryRow.where(repository_row_id: @repo_of.keys).order(:storage_location_id, :id)
                                      .pluck(:repository_row_id, :storage_location_id, :metadata)
                                      .filter_map do |row, location, metadata|
          next unless @locations.readable?(location)

          [row, Placement.new(location_id: location,
                              slot: ::StorageLocationRepositoryRow.new(metadata: metadata).human_readable_position)]
        end.group_by(&:first).transform_values { |pairs| pairs.map(&:last) }
      end
    end
  end
end
