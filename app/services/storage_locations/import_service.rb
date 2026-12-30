# frozen_string_literal: true

require 'caxlsx'

module StorageLocations
  class ImportService
    class PositionNotValid < StandardError; end

    def initialize(storage_location, file, user)
      @storage_location = storage_location
      @assigned_count = 0
      @unassigned_count = 0
      @sheet = SpreadsheetParser.open_spreadsheet(file)
      @user = user
    end

    def import_items
      @rows = SpreadsheetParser.spreadsheet_enumerator(@sheet).to_a
      return { status: :error, message: I18n.t('storage_locations.show.import_modal.errors.invalid_structure') } if @rows.empty?

      # Check if the file has proper headers
      header = SpreadsheetParser.parse_row(@rows[0], @sheet)
      return { status: :error, message: I18n.t('storage_locations.show.import_modal.errors.invalid_structure') } unless header[0] == 'Box position' && header[1] == 'Item ID'

      parse_rows!

      # Every id must read as a whole number before anything changes: Rails would read "12x" as item 12.
      # (and fit a database id: a pasted barcode number would otherwise raise a range error, a server error instead of this message)
      if (bad = @rows.find { |r| r[:repository_row_id].present? && !(r[:repository_row_id].is_a?(Integer) && r[:repository_row_id].between?(1, (2**63) - 1)) })
        return { status: :error, message: I18n.t('storage_locations.show.import_modal.errors.invalid_item', row_id: bad[:repository_row_id]) }
      end

      # Check duplicate positions in the file
      if @storage_location.with_grid? && @rows.pluck(:position).uniq.length != @rows.length
        return { status: :error, message: I18n.t('storage_locations.show.import_modal.errors.invalid_position') }
      end

      # Check if duplicate repository rows are present in the file
      if !@storage_location.with_grid? && @rows.pluck(:repository_row_id).uniq.length != @rows.length
        return { status: :error, message: I18n.t('storage_locations.show.import_modal.errors.duplicate_items') }
      end

      ActiveRecord::Base.transaction do
        unassign_repository_rows! if @storage_location.with_grid?

        @rows.each do |row|
          next if row[:repository_row_id].blank?

          if @storage_location.with_grid? && !position_valid?(row[:position])
            @error_message = I18n.t('storage_locations.show.import_modal.errors.invalid_position')
            raise ActiveRecord::RecordInvalid
          end

          # only an active item of an active inventory the importing user may read in the box's team (as the item picker offers):
          # a mistyped id no longer places an archived item or one from an inventory the user cannot see (review finding S1)
          unless placeable_rows.exists?(id: row[:repository_row_id])
            @error_message = I18n.t('storage_locations.show.import_modal.errors.invalid_item', row_id: row[:repository_row_id])
            raise ActiveRecord::RecordNotFound
          end

          import_row!(row)
        end
      end

      { status: :ok, assigned_count: @assigned_count, unassigned_count: @unassigned_count, updated_count: @updated_count }
    rescue ActiveRecord::RecordNotFound, ActiveRecord::RecordInvalid
      { status: :error, message: @error_message }
    rescue PositionNotValid
      { status: :error, message: I18n.t('storage_locations.show.import_modal.errors.invalid_position') }
    end

    private

    def placeable_rows
      teams = [@storage_location.team, @user.current_team].compact.uniq # the box's team, or the user's own for a shared box
      RepositoryRow.active.where(parent_id: nil, repository: Repository.active.readable_by_user(@user, teams))
    end

    def parse_rows!
      # Remove first row
      @rows.shift

      @rows.map! do |r|
        row = SpreadsheetParser.parse_row(r, @sheet)
        {
          position: convert_position_letter_to_number(row[0]),
          repository_row_id: item_id(row[1])
        }
      end

      @rows.reject! { |r| r[:repository_row_id].blank? && r[:position].blank? }
    end

    # The id as an Integer, so it matches the placements already in the box (kept as text, it never did, and every placement
    # was discarded and re-created). "IT123", "123", "IT0123", "123.0" (a formatted xlsx number) and a whole number from an xlsx
    # cell (a BigDecimal) all give 123; anything else stays as written and import_items refuses the file before changing anything.
    def item_id(value)
      return if value.blank?
      return value.to_i if value.is_a?(Numeric) && value.finite? && value == value.to_i

      text = value.to_s.sub(/\A[[:space:]]+/, '').sub(/[[:space:]]+\z/, '')
      text.match?(/\A(IT)?\d+(\.0+)?\z/) ? text.delete_prefix('IT').to_i : text
    end

    def import_row!(row)
      storage_location_repository_row = if @storage_location.with_grid?
                                          @storage_location.storage_location_repository_rows
                                                           .find_or_initialize_by(
                                                             repository_row_id: row[:repository_row_id],
                                                             metadata: { position: row[:position] }
                                                           )
                                        else
                                          @storage_location.storage_location_repository_rows
                                                           .find_or_initialize_by(repository_row_id: row[:repository_row_id])
                                        end

      if storage_location_repository_row.new_record?
        @assigned_count += 1
        storage_location_repository_row.update!(created_by: @user)
      end
    end

    def unassign_repository_rows!
      @storage_location.storage_location_repository_rows.each do |s|
        if @rows.exclude?({ position: s.metadata['position'], repository_row_id: s.repository_row_id })
          @unassigned_count += 1
          s.discard
        end
      end
    end

    def position_valid?(position)
      return false unless position.is_a?(Array) && position.size == 2 && position.all? { |p| p.to_i.positive? }   # blank cell: invalid, not a crash

      position[0].to_i <= @storage_location.grid_size[0].to_i && position[1].to_i <= @storage_location.grid_size[1].to_i
    end

    def convert_position_letter_to_number(position)
      # A blank cell is no position (a CSV gives "" where an xlsx gives nil): needed for places without a grid.
      return if position.blank?

      raise PositionNotValid unless position.to_s.match?(/^[A-Z]\d+$/)

      column_letter = position[0]
      row_number = position[1..]

      [column_letter.ord - 64, row_number.to_i]
    end
  end
end
