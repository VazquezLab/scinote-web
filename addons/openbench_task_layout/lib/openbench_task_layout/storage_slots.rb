# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # One kept item per storage grid slot, also under concurrency.
  #
  # Core guards a slot only with StorageLocationRepositoryRow#ensure_uniq_position, an `exists?` check: two placements into
  # the same empty slot whose transactions overlap both pass it and both commit. The add-on migration
  # (db/migrate/20261130120000_obt_unique_storage_slot.rb) adds the partial unique index INDEX on (storage_location_id,
  # metadata->'position') over kept rows with a non-null position. The losing write then waits for the winner and fails when
  # it commits. This file turns that failure into SciNote's own feedback:
  # - SlotTaken (model): each placement save runs in a savepoint; a violation of INDEX becomes core's "Position already taken"
  #   error (save -> false, save! -> RecordInvalid), so the controllers' existing 422 handling and the Vue flash show it.
  #   Digit-string coordinates (form-encoded requests) are stored as integers, and grid positions must be exactly two positive
  #   integers, so one slot has one stored form.
  # - The gridless-box index GRIDLESS_INDEX (db/migrate/20261228010000_obt_unique_gridless_placement.rb): an item once per box
  #   without a grid; a violation becomes core's "already in this box" message (review finding S7).
  # - ImportMessage (StorageLocations::ImportService): a rejected row gives the import its message (core leaves it nil).
  # - PlacementRequests (StorageLocationRepositoryRowsController): a slot chosen for replacement is re-selected under a row
  #   lock at its container and coordinates (a stale or concurrently changed occupant -> 422 STALE, nothing saved); `move` and
  #   `update` (core actions re-implemented) re-read their placement under a lock while still kept (gone -> 422 STALE) and
  #   `update` makes one save attempt (core saved twice); a database deadlock between placement requests -> 409 RETRY.
  # - ImportRequests (StorageLocationsController#import_container): deadlock -> 409 RETRY.
  #
  # Installed from the engine's to_prepare block (re-applied after every code reload). CHECK ON EVERY SCINOTE UPGRADE: see the
  # README "Upstream dependencies" paragraph on storage slots.
  module StorageSlots
    INDEX = 'obt_storage_slot_unique'
    GRIDLESS_INDEX = 'obt_gridless_placement_unique'
    STALE = 'The item in this position changed since you selected it. Nothing was saved. Refresh and try again.'
    RETRY = 'Someone else changed this box at the same time. Nothing was saved. Refresh and try again.'
    INVALID_POSITION = 'Invalid position: a box position is a column and a row.'

    module SlotTaken
      def save(**options, &block)
        StorageSlots.canonical_position!(self)
        saved = false
        self.class.transaction(requires_new: true) { (saved = super) || raise(ActiveRecord::Rollback) }
        saved
      rescue ActiveRecord::RecordNotUnique => e
        raise unless StorageSlots.slot_violation?(e) || StorageSlots.gridless_violation?(e)

        StorageSlots.add_taken_error(self, e)
        false
      end

      def save!(**options, &block)
        StorageSlots.canonical_position!(self)
        self.class.transaction(requires_new: true) { super }
      rescue ActiveRecord::RecordNotUnique => e
        raise unless StorageSlots.slot_violation?(e) || StorageSlots.gridless_violation?(e)

        StorageSlots.add_taken_error(self, e)
        raise ActiveRecord::RecordInvalid, self
      end

      # Core's grid-only presence check, plus the shape the index relies on: exactly [column, row], positive integers
      # (core renders only the first two values, so [2, 2, 0] would otherwise be a second "B2").
      def position_must_be_present
        super
        position = metadata['position']
        return if position.blank? || StorageSlots.slot_shape?(position)

        errors.add(:base, INVALID_POSITION)
      end
    end

    module ImportMessage
      private

      def import_row!(row)
        super
      rescue ActiveRecord::RecordInvalid => e
        @error_message ||= e.record.errors.full_messages.join(', ')
        raise
      end
    end

    module PlacementRequests
      def create
        super
      rescue ActiveRecord::Deadlocked
        raise if performed?

        render json: { errors: [RETRY] }, status: :conflict
      end

      # Core's #move, on the source re-read under a lock while still kept: two moves of the same placement would otherwise both
      # discard it (the second UPDATE waits, then rewrites the discarded row) and both place the item.
      def move
        ActiveRecord::Base.transaction do
          @storage_location_repository_row = ::StorageLocationRepositoryRow.kept.lock
                                                                           .find_by(id: @storage_location_repository_row.id)
          StorageSlots.raise_stale! unless @storage_location_repository_row

          @original_storage_location = @storage_location_repository_row.storage_location
          @original_position = @storage_location_repository_row.human_readable_position

          StockFromSlots.internal(@storage_location_repository_row).discard || StorageSlots.raise_stale!

          metadata = if @storage_location.with_grid?
                       { position: params[:positions][0][0..1] } # For now, we only support moving one row at a time
                     else
                       {}
                     end

          moved_item = @storage_location_repository_row.repository_row # the placement's own item, never the one a request names
          @storage_location_repository_row = ::StorageLocationRepositoryRow.create!(
            repository_row: moved_item,
            storage_location: @storage_location,
            metadata: metadata,
            created_by: current_user
          )
          log_activity(
            :storage_location_repository_row_moved,
            {
              storage_location_original: @original_storage_location.id,
              position_original: @original_position,
              repository_row: @storage_location_repository_row.repository_row_id,
              position: @storage_location_repository_row.human_readable_position
            }
          )
          render json: @storage_location_repository_row,
                 serializer: Lists::StorageLocationRepositoryRowSerializer
        rescue ActiveRecord::RecordInvalid => e
          render json: { errors: e.record.errors.full_messages }, status: :unprocessable_entity
          raise ActiveRecord::Rollback
        end
      rescue ActiveRecord::Deadlocked
        raise if performed?

        render json: { errors: [RETRY] }, status: :conflict
      end

      # Core's #update with ONE save attempt (core calls update and then save again, which could turn a lost slot into a success),
      # on the row re-read under a lock while still kept (a concurrent replacement or move may have discarded it meanwhile).
      def update
        ActiveRecord::Base.transaction do
          @storage_location_repository_row = ::StorageLocationRepositoryRow.kept.lock
                                                                           .find_by(id: @storage_location_repository_row.id)
          unless @storage_location_repository_row
            render json: { errors: [STALE] }, status: :unprocessable_entity
            next
          end

          if @storage_location_repository_row.update(storage_location_repository_row_params)
            log_activity(:storage_location_repository_row_moved, {
                           repository_row: @storage_location_repository_row.repository_row_id,
                           position: @storage_location_repository_row.human_readable_position
                         })
            render json: @storage_location_repository_row,
                   serializer: Lists::StorageLocationRepositoryRowSerializer
          else
            render json: { errors: @storage_location_repository_row.errors.full_messages }, status: :unprocessable_entity
          end
        end
      rescue ActiveRecord::Deadlocked
        raise if performed?

        render json: { errors: [RETRY] }, status: :conflict
      end

      private

      # Core's create passes `find_by(id: position[2][:id])` (maybe nil) for a slot the user chose to replace; destroy passes
      # its loaded row. For create, lock the occupant only if it is still kept at that container and coordinates.
      def discard_storage_location_repository_rows(row)
        return super unless action_name == 'create'

        locked = row && StorageSlots.lock_occupant(row, @storage_location, params[:positions])
        StorageSlots.raise_stale! unless locked
        super(locked) || StorageSlots.raise_stale!
      end
    end

    module ImportRequests
      def import_container
        super
      rescue ActiveRecord::Deadlocked
        raise if performed?

        render json: { status: :error, message: RETRY }, status: :conflict
      end
    end

    def self.slot_violation?(error) = constraint(error) == INDEX

    # the same item twice in one box without a grid (db/migrate/20261228010000_obt_unique_gridless_placement.rb)
    def self.gridless_violation?(error) = constraint(error) == GRIDLESS_INDEX

    def self.constraint(error)
      cause = error.cause
      cause.respond_to?(:result) ? cause.result&.error_field(PG::PG_DIAG_CONSTRAINT_NAME) : nil
    end

    # One stored form per slot: integer coordinates. A form-encoded request could otherwise store ["2", "2"] next to [2, 2]
    # (different JSON values for core's validator and for the index). Only all-digit strings are converted.
    def self.canonical_position!(record)
      position = record.metadata.is_a?(Hash) ? record.metadata['position'] : nil
      canonical = canonical(position)
      record.metadata = record.metadata.merge('position' => canonical) if canonical != position
    end

    # The position with all-digit string coordinates as integers; anything else unchanged.
    def self.canonical(position)
      return position unless position.is_a?(Array) && position.any?(String)
      return position unless position.all? { |c| c.is_a?(Integer) || (c.is_a?(String) && c.match?(/\A\d+\z/)) }

      position.map(&:to_i)
    end

    def self.slot_shape?(position)
      position.is_a?(Array) && position.size == 2 && position.all? { |c| c.is_a?(Integer) && c.positive? }
    end

    def self.add_taken_error(record, error = nil)
      key = error && gridless_violation?(error) ? 'not_uniq_repository_row' : 'not_uniq_position'
      record.errors.add(:base, I18n.t("activerecord.errors.models.storage_location.#{key}"))
    end

    def self.raise_stale!
      record = ::StorageLocationRepositoryRow.new
      record.errors.add(:base, STALE)
      raise ActiveRecord::RecordInvalid, record
    end

    # The requested coordinates for this occupant (ids cast like core's find_by), then the row locked only if it is still kept
    # there. FOR UPDATE re-checks the WHERE on the newest row version after waiting, so a concurrent discard or move -> nil.
    def self.lock_occupant(row, storage_location, positions)
      id_type = ::StorageLocationRepositoryRow.type_for_attribute(:id)
      entry = Array(positions).find do |position|
        flags = position.is_a?(Array) ? position[2] : nil
        flags.respond_to?(:dig) && flags.dig(:occupied) && id_type.cast(flags.dig(:id)) == row.id
      end
      coordinates = entry && canonical(entry[0..1].to_a)
      return nil unless coordinates.is_a?(Array) && coordinates.size == 2

      ::StorageLocationRepositoryRow.kept
                                    .where(id: row.id, storage_location_id: storage_location.id)
                                    .where("metadata->'position' = ?", coordinates.to_json)
                                    .lock.first
    end

    def self.install!
      model = ::StorageLocationRepositoryRow
      model.prepend(SlotTaken) unless model < SlotTaken
      import = ::StorageLocations::ImportService
      import.prepend(ImportMessage) unless import < ImportMessage
      placements = ::StorageLocationRepositoryRowsController
      placements.prepend(PlacementRequests) unless placements < PlacementRequests
      locations = ::StorageLocationsController
      locations.prepend(ImportRequests) unless locations < ImportRequests
    end
  end
end
