# frozen_string_literal: true

module ImportRepository
  class ParseRepository
    include ActionView::Helpers::TextHelper
    def initialize(options)
      @file = options.fetch(:file)
      @date_format = options[:date_format]
      @repository = options.fetch(:repository)
      @session = options.fetch(:session)
    end

    def data
      sheet = SpreadsheetParser.open_spreadsheet(@file)
      header, columns = SpreadsheetParser.first_two_rows(sheet, date_format: @date_format)
      # Fill in fields for dropdown
      @repository.importable_repository_fields.transform_values! do |name|
        truncate(name, length: Constants::NAME_TRUNCATION_LENGTH_DROPDOWN)
      end
      Data.new(header,
               columns,
               @repository.importable_repository_fields,
               @repository,
               paired_columns(header))
    end

    # Fork (ontology-bound columns): { "<sheet index of a '<column> ID' column>" => <sheet index of '<column>'> } for each pair whose
    # name is an ontology-bound list / checklist column. The import feeds the ID column into that column (add-on ontology_import.rb), so
    # the mapping step shows it as paired instead of offering it for mapping.
    def paired_columns(header)
      names = Array(header).map { |h| h.to_s.squish.downcase }
      bound = @repository.repository_columns.select { |c| c.ontology.present? }.map { |c| c.name.squish.downcase }
      names.each_with_index.each_with_object({}) do |(name, j), out|
        base = name.delete_suffix(' id')
        next if base == name || !bound.include?(base)

        i = names.index(base)
        out[j.to_s] = i if i
      end
    end

    def rows_count
      @rows_count ||= Roo::Spreadsheet.open(@file).last_row
    end

    def too_large?
      @file.size > Rails.configuration.x.file_max_size_mb.megabytes
    end

    def has_too_many_rows?
      rows_count.present? && rows_count > Constants::IMPORT_REPOSITORY_ITEMS_LIMIT
    end

    def has_too_little_rows?
      rows_count.nil? || rows_count < Constants::IMPORT_REPOSITORY_ITEMS_MIN_LIMIT
    end

    def generate_temp_file
      # Save file for next step (importing)
      temp_file = TempFile.new(
        session_id: @session.id,
        file: @file
      )

      if temp_file.save
        TempFile.destroy_obsolete(temp_file.id)
        return temp_file
      end
    end

    Data = Struct.new(
      :header, :columns, :available_fields, :repository, :paired_columns
    )
  end
end
