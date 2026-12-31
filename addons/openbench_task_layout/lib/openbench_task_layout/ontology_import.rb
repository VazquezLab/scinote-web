# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require_relative 'ontology'

module OpenbenchTaskLayout
  # Inventory import into ontology-bound columns (plan .trial/plans/ontology-menus/plan-v4.md §6, owner 2026-12-31). A value may be a
  # UBERON / CL ID (any accepted spelling), a name, or both ("heart [UBERON:0000948]"); rows may mix forms; a multi-select cell may hold
  # several values (the column's delimiter). Each value is split into a name part and an ID part and resolved to a term:
  #   1. an ID -> that term (alt_id / replaced_by included); a different name next to it -> warning "name and ID disagree";
  #   2. no ID -> exact label, then exact synonym, then a typo-tolerant match (warning "matched by similarity" for a person to confirm);
  #      the column's lab terms (options without an ID) match by name;
  #   3. no match or several equally good candidates -> the row is invalid ("unknown term" / "ambiguous").
  # What is written is the term's option (created with its ID if missing; label from the ontology). A file with both "<column>" and
  # "<column> ID" (as the export writes) is paired automatically: the ID column is not mapped separately (core's duplicate-column guard)
  # and feeds the ID part of the same rows. A blank cell never erases the current value of an ontology-bound column.
  module OntologyImport
    # Lab shorthand for mixed cultures (owner 2026-12-31): recorded as the real cell types.
    CELL_ALIASES = { /\Amixed\s*\(?\s*fibroblast\s*\+\s*epithelial\s*\)?\z/i => %w(CL:0000057 CL:0000066) }.freeze

    module_function

    def bound?(column) = column.respond_to?(:ontology) && column.ontology.present? && Ontology.scope_of(column)

    def delimiter(column)
      column.repository_checklist_value? ? column.delimiter_char : nil
    end

    def parts(column, text)
      return [] if text.blank?
      return [text.to_s] unless column.repository_checklist_value?

      # the column's delimiter, and " | " as SciNote shows multi-select values (ontology labels never contain "|")
      ::RepositoryImportParser::Util.split_by_delimiter(text: text.to_s, delimiter: column.delimiter_char)
                                    .flat_map { |part| part.to_s.split('|') }.map(&:squish).reject(&:empty?)
    end

    # Resolve one cell: { labels: [option labels to write], warnings: [...], errors: [...] }. Creates missing options (with their ID)
    # inside the caller's transaction (a preview rolls it back).
    def resolve_cell(column, raw, id_raw, user)
      scope = Ontology.scope_of(column)
      out = { labels: [], warnings: [], errors: [] }
      names = parts(column, raw)
      ids = parts(column, id_raw)
      pairs = ids.any? ? pair_ids(column, scope, ids, names, out) : names.map { |text| Ontology.split(text) }
      pairs.each do |curie, name|
        terms = terms_for(column, scope, curie, name, out)
        next if terms.nil?

        terms.each do |term|
          if term.is_a?(String) # a lab term: the existing option's label
            out[:labels] << term
            next
          end
          option, = ::ActiveRecord::Base.transaction(requires_new: true) do
            column.lock!
            Ontology.option_for!(column, term, user)
          end
          reset_options(column)
          out[:labels] << option.data
        rescue ArgumentError => e
          out[:errors] << "#{column.name}: #{e.message}"
        end
      end
      out[:labels].uniq!
      out
    end

    # A name column and its "<column> ID" column: each ID is one value; a name that is the label or a synonym of one of those terms is
    # that value; names left over are values of their own (lab terms have no ID, as the export writes them). One name and one ID that
    # do not match: the ID is used, with a warning.
    def pair_ids(column, scope, ids, names, out)
      terms = ids.map { |id| [id, (n = Ontology.normalize(id)) && Ontology.resolve(n)] }
      left = names.dup
      pairs = terms.map do |id, term|
        hit = term && left.find { |name| names_of(term).include?(name.squish.downcase) }
        left.delete_at(left.index(hit)) if hit
        [id, hit]
      end
      if ids.size == 1 && names.size == 1 && left.size == 1
        term = terms.first.last
        if term && Ontology.in_scope?(term, scope)
          out[:warnings] << "#{column.name}: name and ID disagree: \"#{left.first.truncate(40)}\" vs #{term.curie} (#{term.label}); the ID is used"
        end
        return pairs
      end
      pairs + left.map { |name| [nil, name] }
    end

    # The terms for one value, or nil (error recorded). A lab term comes back as its label (String).
    def terms_for(column, scope, curie, name, out)
      if curie.present?
        normalized = Ontology.normalize(curie)
        term = normalized && Ontology.resolve(normalized)
        unless term && Ontology.in_scope?(term, scope)
          out[:errors] << "#{column.name}: unknown #{scope[:prefix]} ID \"#{curie.to_s.truncate(30)}\""
          return nil
        end
        if name.present? && !names_of(term).include?(name.to_s.squish.downcase)
          out[:warnings] << "#{column.name}: name and ID disagree: \"#{name.to_s.truncate(40)}\" vs #{term.curie} (#{term.label}); the ID is used"
        end
        return [term]
      end
      text = name.to_s.squish
      return [] if text.empty?

      if scope[:prefix] == 'CL' && (alias_ids = CELL_ALIASES.find { |pattern, _| pattern.match?(text) }&.last)
        return alias_ids.filter_map { |id| Ontology.resolve(id) }
      end
      lab = lab_term(column, text)
      return [lab] if lab

      term, how, candidates = Ontology.match_name(scope, text)
      case how
      when :label, :synonym then [term]
      when :similar
        out[:warnings] << "#{column.name}: matched by similarity: \"#{text.truncate(40)}\" -> #{term.label} (#{term.curie}); please check"
        [term]
      when :ambiguous
        list = Array(candidates).first(3).map { |t| "#{t.label} (#{t.curie})" }.join(' or ')
        out[:errors] << "#{column.name}: ambiguous term \"#{text.truncate(40)}\": #{list}? Give its UBERON / CL ID"
        nil
      else
        out[:errors] << "#{column.name}: unknown term \"#{text.truncate(40)}\"; give its UBERON / CL ID or pick it in the menu"
        nil
      end
    end

    def names_of(term) = ([term.label] + term.synonyms).map { |n| n.to_s.squish.downcase }

    # An option of the column without an ontology ID whose label matches (a lab term such as "fibroblast-like").
    def lab_term(column, text)
      klass = Ontology.option_class(column)
      mapped = OptionTerm.where(option_type: klass.name).select(:option_id)
      klass.where(repository_column_id: column.id).where.not(id: mapped)
           .where('LOWER(data) = ?', text.downcase).pick(:data)
    end

    def reset_options(column)
      column.association(column.repository_checklist_value? ? :repository_checklist_items : :repository_list_items).reset
    end

    # ---- importer hooks ----------------------------------------------------------------------------------------------------------

    # "<column>" + "<column> ID" in one file: the ID column feeds the ID part of the mapped ontology column (not mapped by itself).
    module Pairing
      def run
        obt_pair_id_columns
        super
      end

      private

      def obt_pair_id_columns
        @obt_id_index = {}
        return if @rows.blank?

        mapping = @mappings.respond_to?(:to_unsafe_h) ? @mappings.to_unsafe_h : @mappings.to_h
        header = ::SpreadsheetParser.parse_row(@rows.first, @sheet).map { |h| h.to_s.squish.downcase }
        ids = mapping.values.map { |v| v.to_s.to_i }.select(&:positive?)
        columns = @repository.repository_columns.where(id: ids).index_by(&:id)
        changed = false
        mapping.keys.each do |key|
          index = key.to_s.to_i
          column = columns[mapping[key].to_s.to_i]
          next unless column && OntologyImport.bound?(column)

          wanted = ["#{header[index]} id", "#{column.name.squish.downcase} id"]
          j = header.each_index.find { |k| k != index && wanted.include?(header[k]) }
          next unless j

          @obt_id_index[column.id] = j
          id_key = mapping.keys.find { |k| k.to_s == j.to_s }
          mapping[id_key || j.to_s] = 'do_not_import' # the ID column only feeds this column (core refuses one column mapped twice)
          changed = true
        end
        @mappings = mapping if changed
      end
    end

    # Resolves ontology-bound cells before core imports them; warnings and errors end up on the row; blanks keep the current value.
    module Rows
      private

      def import_row(repository_row, values)
        bound = @columns.each_with_index.select { |column, _| column && OntologyImport.bound?(column) }
        return super if bound.empty?

        result = nil
        # options created for a row that is then skipped are rolled back with it (a savepoint); the columns drop cached options
        ::ActiveRecord::Base.transaction(requires_new: true) do
          result = obt_import_row(repository_row, values, bound) { |row, vals| super(row, vals) }
          raise ::ActiveRecord::Rollback if result.nil? && !@preview
        end
        bound.each { |column, _| OntologyImport.reset_options(column) } if result.nil?
        result
      end

      def obt_import_row(repository_row, values, bound)
        values = values.dup
        warnings = []
        errors = []
        blanks = []
        bound.each do |column, index|
          id_index = @obt_id_index && @obt_id_index[column.id]
          raw = values[index]
          id_raw = id_index ? values[id_index] : nil
          if raw.blank? && id_raw.blank?
            blanks << index
            next
          end
          res = OntologyImport.resolve_cell(column, raw, id_raw, @user)
          warnings.concat(res[:warnings])
          errors.concat(res[:errors])
          sep = OntologyImport.delimiter(column)
          values[index] = sep ? res[:labels].join(sep) : res[:labels].first
          blanks << index if values[index].blank?
        end
        return nil if errors.any? && !@preview

        counts = [@created_rows_count, @updated_rows_count]
        saved = blanks.to_h { |i| [i, @columns[i]] }
        saved.each_key { |i| @columns[i] = nil } # core skips unmapped columns: a blank never erases
        result = begin
          yield(repository_row, values)
        ensure
          saved.each { |i, column| @columns[i] = column }
        end
        return result unless result

        result.obt_import_warnings = warnings if result.respond_to?(:obt_import_warnings=)
        if errors.any?
          @created_rows_count, @updated_rows_count = counts
          result.import_status = 'invalid'
          result.import_message = [result.import_message.presence, *errors].compact.join(', ')
        end
        result
      end
    end

    def install!
      ::RepositoryRow.attr_accessor(:obt_import_warnings) unless ::RepositoryRow.method_defined?(:obt_import_warnings)
      importer = ::RepositoryImportParser::Importer
      importer.prepend(Rows) unless importer < Rows
      importer.prepend(Pairing) unless importer < Pairing
    end
  end
end
