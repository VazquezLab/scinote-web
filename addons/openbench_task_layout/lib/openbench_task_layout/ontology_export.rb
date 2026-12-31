# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require_relative 'ontology'

module OpenbenchTaskLayout
  # Inventory export (CSV and XLSX, including the empty XLSX template): after each ontology-bound column, a "<column> ID" column with the
  # UBERON / CL IDs of its values (delimiter-separated for multi-select columns, blank for lab terms). Re-importing the file works: the
  # import pairs "<column>" and "<column> ID" (ontology_import.rb). Plan .trial/plans/ontology-menus/plan-v4.md §7.
  module OntologyExport
    SUFFIX = ' ID'

    module_function

    # { column id => { option id => curie } } for the bound columns among column_ids.
    def maps_for(repository, column_ids)
      ids = Array(column_ids).select { |c| c.is_a?(Integer) && c.positive? }
      repository.repository_columns.where(id: ids).select { |c| OntologyImport.bound?(c) }.to_h { |c| [c.id, OptionTerm.map_for(c)] }
    end

    # Positions in the header/row arrays where an ID column goes (after each bound column), following core's layout: -1/-2 add nothing,
    # -11 adds two (parents, children), every other id one.
    def insert_after(column_ids, maps)
      position = 0
      Array(column_ids).filter_map do |c_id|
        case c_id
        when -1, -2 then next
        when -11 then position += 2
        else position += 1
        end
        [position, c_id] if maps.key?(c_id)
      end
    end

    def curies_for(row, column_id, map, column)
      cell = row.repository_cells.find { |c| c.repository_column_id == column_id }
      return '' unless cell

      ids = case cell.value
            when ::RepositoryListValue then [cell.value.repository_list_item_id]
            when ::RepositoryChecklistValue then cell.value.repository_checklist_items.map(&:id)
            else []
            end
      sep = column.repository_checklist_value? ? column.delimiter_char : ''
      ids.filter_map { |id| map[id] }.join(sep == "\n" ? "\n" : sep)
    end

    def splice(array, inserts)
      out = array.dup
      inserts.reverse_each { |position, value| out.insert(position, value) }
      out
    end

    # Prepended on the singleton classes of RepositoryCsvExport and RepositoryXlsxExport.
    module Hooks
      private

      def build_header(repository, column_ids, add_consumption)
        header = super
        maps = OntologyExport.maps_for(repository, column_ids)
        Thread.current[:obt_export_ontology] = maps.empty? ? nil : { repository: repository, maps: maps,
                                                                     columns: repository.repository_columns.where(id: maps.keys).index_by(&:id) }
        return header if maps.empty?

        names = Thread.current[:obt_export_ontology][:columns]
        OntologyExport.splice(header, OntologyExport.insert_after(column_ids, maps).map { |pos, c_id| [pos, "#{names[c_id].name}#{SUFFIX}"] })
      end

      def build_row(user, row, column_ids, *rest)
        data = super
        ctx = Thread.current[:obt_export_ontology]
        return data unless ctx

        inserts = OntologyExport.insert_after(column_ids, ctx[:maps]).map do |pos, c_id|
          [pos, OntologyExport.curies_for(row, c_id, ctx[:maps][c_id], ctx[:columns][c_id])]
        end
        OntologyExport.splice(data, inserts)
      end
    end

    def install!
      [::RepositoryCsvExport, ::RepositoryXlsxExport].each do |klass|
        target = klass.singleton_class
        target.prepend(Hooks) unless target < Hooks
      end
    end
  end
end
