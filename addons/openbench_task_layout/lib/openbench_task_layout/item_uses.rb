# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require 'digest'
require_relative 'stock_gate'
require_relative 'stock_guards'
require_relative 'stock_consumption'

module OpenbenchTaskLayout
  # Recorded uses: "Used..." in Notes and "Record use" on the task. One use = assignment (if missing) + stock + freed slot + the use row,
  # in one transaction under the gate, or nothing. Only these requests, Undo and core's Consume change a task's consumption: never the
  # text of a note. Undo corrects a mistake or takes back what was not used; the use stays on record.
  #
  # Also here: the limits for core's own Consume (web and REST), called from StockGuards::Consume.
  #
  # Settings: OBT_CONTAINER_UNITS (units counted in whole containers, each with its place; default vial,tube,bottle),
  # OBT_GRID_INVENTORIES (inventories whose stock only goes down through a recorded use; default Cell_Lots,Samples),
  # OBT_USED_IN_NOTES=false (hides "Used..." in the Notes picker; everything else stays).
  #
  # CHECK ON EVERY SCINOTE UPGRADE: README "Upstream dependencies", recorded uses.
  module ItemUses
    Refused = StockGate::Refused
    UUID = /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/
    BLOCKED = %w(hold closed).freeze
    TEXT_LIMIT = 1000

    module_function

    def words(name, default) = ENV.fetch(name, default).split(',').map { |word| word.strip.downcase }.reject(&:empty?)
    def in_notes? = ENV['OBT_USED_IN_NOTES'] != 'false'

    # --- reading -----------------------------------------------------------------------------------------------------------------

    def counted?(unit) = unit.present? && words('OBT_CONTAINER_UNITS', 'vial,tube,bottle,aliquot').include?(unit.strip.downcase.delete_suffix('s'))

    def stock(item) = StockGuards.snapshot(StockGuards.stock_value_id(item.id))


    # The item's places in boxes with a grid (every other place says nothing about single containers).
    def placements(item)
      ::StorageLocationRepositoryRow.kept.where(repository_row_id: item.id).joins(:storage_location).merge(::StorageLocation.kept)
                                    .where("storage_locations.metadata->>'display_type' = 'grid'").includes(:storage_location).order(:id)
                                    .select { |place| place.metadata['position'].present? }
    end

    def label(box, position) = "#{box.name} #{('A'..'Z').to_a[position[0] - 1]}#{position[1]}"

    # A grid box's empty slots ([] for a box without a grid).
    def free_slots(box)
      (box.available_positions || {}).flat_map do |row, columns|
        columns.map { |column| { location_id: box.id, position: [row, column], label: label(box, [row, column]) } }
      end
    end

    def grid_inventories = words('OBT_GRID_INVENTORIES', 'Cell_Lots,Samples')

    def grid_managed?(item)
      grid_inventories.include?(item.repository.name.strip.downcase) || placements(item).any?
    end

    # What the column named Status says, or nil.
    def status(item)
      cells = item.repository_cells.joins(:repository_column).where(value_type: %w(RepositoryListValue RepositoryStatusValue))
                  .where('LOWER(repository_columns.name) = ?', 'status')
      # a status item's `data` starts with its icon
      cells.filter_map { |cell| cell.value_type == 'RepositoryListValue' ? cell.value&.repository_list_item&.data : cell.value&.repository_status_item&.status }
           .first&.strip
    end

    # 'Hold' or 'Closed', else nil.
    def blocked_status(item) = status(item).then { |text| text if BLOCKED.include?(text.to_s.downcase) }

    # Why this item cannot be used in this task now, or nil.
    def refusal(item, task)
      return 'This task is archived.' if task.archived_branch?
      return "#{item.name} is archived." if item.archived? || item.repository.archived?

      status = blocked_status(item)
      return "#{item.name} is set to #{status}." if status

      balance = stock(item)
      "#{item.name} has no stock left." if balance && balance.amount <= 0 && amount_required?(item)
    end

    # The item, if this person may see it and the task's team has it (snapshots are not items).
    def item_for(user, task, id)
      item = ::RepositoryRow.find_by(id: id)
      repository = item && ::Repository.find_by(id: item.repository_id)
      return unless repository && (repository.team_id == task.team.id || repository.shared_with?(task.team))

      item if can?(:read_repository, user, repository)
    end

    def can?(permission, user, object) = Ability.new.public_send(:"can_#{permission}?", user, object)

    class Ability
      include Canaid::Helpers::PermissionsHelper
    end

    def form(user, task, item)
      balance = stock(item)
      { item: item.id.base62_encode, name: item.name, unit: balance&.unit, counted: counted?(balance&.unit), stock: !balance.nil?,
        balance: balance && StockGuards.quantity(balance.amount, balance.unit), amount_required: amount_required?(item),
        slots: placements(item).select { |place| box_readable?(user, task.team, place.storage_location) }.map { |place| { id: slot_key(place), label: label(place.storage_location, place.metadata['position']) } },
        refusal: refusal(item, task) || missing_permission(user, task, assign: !assigned?(task, item), consume: amount_required?(item)) }
    end

    # Optional when the item's "Monitor stock" switch is off.
    def amount_required?(item) = Monitoring.on?(item)

    def assigned?(task, item) = task.my_module_repository_rows.exists?(repository_row_id: item.id)

    # The slot as the form showed it: the placement's row keeps its id when someone moves the tube, so the place is part of the key.
    def slot_key(place) = [place.id, place.storage_location_id, *place.metadata['position']].join('-')

    # assign: the item must first be assigned to the task; consume: stock changes.
    def missing_permission(user, task, assign:, consume:)
      return if (!consume || can?(:update_my_module_stock_consumption, user, task)) && (!assign || can?(:assign_my_module_repository_rows, user, task))

      'You cannot change the items of this task.'
    end

    # 1 vial, 2 vials, 5.5 mL
    def amount_text(amount, unit)
      unit = "#{unit}s" if counted?(unit) && amount != 1 && !unit.downcase.end_with?('s')
      StockGuards.quantity(amount, unit)
    end

    # What the use says in a note: "used 2 vials, Box 3 A1, 1 not from a box".
    def text(use)
      return 'used, no amount' unless use.amount

      many = use.amount > 1
      parts = ["used #{amount_text(use.amount, use.unit)}"]
      parts.concat(use.slots.pluck('label')) unless use.emptied # an emptied tube: named below
      parts << (many ? "#{use.outside_quantity} not from a box" : 'not from a box') if use.outside_quantity.positive?
      parts << (many ? "#{use.unknown_quantity} slot not known" : 'slot not known') if use.unknown_quantity.positive?
      parts << ['container empty', *use.slots.pluck('label')].join(', ') if use.emptied
      parts.join(', ')
    end

    # --- core's own Consume -------------------------------------------------------------------------------------------------------

    def recording
      before = ActiveSupport::IsolatedExecutionState[:obt_item_use]
      ActiveSupport::IsolatedExecutionState[:obt_item_use] = true
      yield
    ensure
      ActiveSupport::IsolatedExecutionState[:obt_item_use] = before
    end

    # Called under the gate, before core changes the task's total. Returns the comment to save.
    # places: { slots:, outside:, kept:, freed: } where returned containers of a boxed item are now, and old slots to free; nil = not said, the page then asks (REST:
    # `stock_return`).
    def check_native!(assignment, total, comment, user: nil, places: nil)
      return comment if ActiveSupport::IsolatedExecutionState[:obt_item_use]

      item = assignment.repository_row
      before = assignment.stock_consumption.to_d
      return comment if total == before

      recorded = ItemUse.live.where(task_id: assignment.my_module_id, item_id: item.id).sum(:amount)
      if total < recorded
        raise Refused, "#{StockGuards.quantity(recorded, stock(item)&.unit)} of #{item.name} are recorded uses in this task: " \
                       'the total cannot be lower. Use Undo in "Items used" on the task. Nothing was saved.'
      end
      if total > before
        status = blocked_status(item)
        raise Refused, "#{item.name} is set to #{status}. Nothing was saved." if status
        return comment unless grid_managed?(item)

        raise Refused, "#{item.name} is kept in boxes: use \"Record use\" in \"Items used\" on the task, so its slot is freed too. " \
                       'Nothing was saved.'
      end
      return comment unless places || grid_managed?(item) # an answer always counts, also when a colleague emptied the slot meanwhile

      amount = before - total
      if places.nil? && returned_containers(item, amount).positive?
        raise StockGate::Question.new("Say for each returned container of #{item.name} where it is now (REST: stock_return with slots, outside, " \
                                      'kept, freed). Nothing was saved.', obt_return: return_form(user, assignment.my_module, item, amount))
      end
      raise Refused, "Say in the comment why #{item.name} comes back. Nothing was saved." if comment.blank?

      places ? return!(user, assignment.my_module, item, amount, places, comment) : comment
    end

    # --- containers that come back through Consume ----------------------------------------------------------------------------------

    # How many need an answer: every whole container; for a measured (or broken) amount the tube itself, unless the boxes show it already.
    def returned_containers(item, amount)
      return amount.to_i if counted?(stock(item)&.unit) && amount.frac.zero?

      placements(item).any? ? 0 : 1
    end

    # only boxes this user may see (as #form): with an inventory shared from another team, its boxes stay hidden
    def return_form(user, task, item, amount)
      unit = stock(item)&.unit
      shown = placements(item).select { |place| box_readable?(user, task.team, place.storage_location) }
      { task: task.id, name: item.name, text: amount_text(amount, unit), places: returned_containers(item, amount),
        shown: shown.map { |place| { id: slot_key(place), label: label(place.storage_location, place.metadata['position']) } }, boxes: boxes(user, task.team) }
    end

    # Every box with a grid of the team that the user may see: [{ id:, name: }]
    def boxes(user, team)
      ::StorageLocation.kept.where(team: team, container: true).where("metadata->>'display_type' = 'grid'").order(:name, :id)
                       .select { |box| box_readable?(user, team, box) }.map { |box| { id: box.id, name: box.name } }
    end

    def places_param(value)
      return unless value.respond_to?(:permit)

      given = value.permit(:outside, :kept, freed: [], slots: [:location_id, { position: [] }])
      { slots: Array(given[:slots]).map { |slot| slot_param(slot) }, outside: whole(given[:outside]), kept: whole(given[:kept]),
        freed: Array(given[:freed]).map(&:to_s).uniq }
    end

    def slot_param(slot) = { location_id: whole(slot[:location_id]), position: Array(slot[:position]).map { |n| whole(n) } }

    # Puts them in their slots, in the caller's transaction. Returns the comment with the places added.
    def return!(user, task, item, amount, places, comment)
      count = returned_containers(item, amount)
      if places[:slots].size + places[:outside] + places[:kept] != count
        raise Refused, "#{count} returned containers need an answer where they are now. Nothing was saved. Open Consume again."
      end
      # Nobody moves or removes them until this is saved.
      ::StorageLocationRepositoryRow.kept.where(repository_row_id: item.id).order(:id).lock.load
      ActiveRecord::Base.lease_connection.clear_query_cache
      freed = places[:freed].map { |key| free_slot!(user, task, item, key)[:label] }
      shown = placements(item).size
      raise Refused, "The boxes show only #{shown} of #{item.name}. Nothing was saved." if places[:kept] > shown

      balance = stock(item)
      if counted?(balance.unit) && places[:kept] < count && shown + places[:slots].size + places[:outside] > balance.amount + amount
        raise Refused, "The boxes would then show more of #{item.name} than there is: an old slot is still taken. Choose \"Still in its slot\", " \
                       'or tick the old slot to free it. Nothing was saved.'
      end

      now = places[:slots].map { |slot| fill_slot!(user, task, item, slot)[:label] }
      now << "#{places[:outside]} not in a box" if places[:outside].positive?
      now << "#{places[:kept]} still in its slot" if places[:kept].positive?
      now << "freed: #{freed.join(', ')}" if freed.any?
      now.empty? ? comment : "#{comment} (now: #{now.join(', ')})"
    end

    # --- recording ---------------------------------------------------------------------------------------------------------------

    # params: amount, slots (placement ids), outside, unknown, emptied, comment, recipient, destination
    def record!(user:, task:, item:, uuid:, params: {})
      raise Refused, 'This form is not valid. Open it again. Nothing was saved.' unless uuid.to_s.match?(UUID)

      wanted = normalise(params)
      digest = Digest::SHA256.hexdigest([user.id, task.id, item.id, wanted.values].to_json)
      StockGate.transaction do
        known = ItemUse.find_by(uuid: uuid)
        if known
          next known if known.request_digest == digest

          raise StockGate::StaleStock, 'This form was already saved with other values. Open it again. Nothing was saved.'
        end
        create_use!(user, ::MyModule.find(task.id), ::RepositoryRow.find(item.id), wanted, uuid: uuid, request_digest: digest)
      end
    end

    def create_use!(user, task, item, wanted, **keys)
      StockGuards.kept_inventory!(item.repository_id)
      visible!(user, task, item)
      reason = missing_permission(user, task, assign: !assigned?(task, item), consume: !wanted[:amount].nil?) || refusal(item, task)
      raise Refused, "#{reason} Nothing was saved." if reason

      balance = stock(item)
      check_amount!(item, balance, wanted)
      row = task.my_module_repository_rows.find_by(repository_row_id: item.id) || assign!(user, task, item)
      ledger_id = change_total!(user, task, row, wanted[:amount], wanted[:comment]) if wanted[:amount]
      slots = wanted[:slots].map { |key| free_slot!(user, task, item, key) }
      ItemUse.create!(keys.merge(wanted.except(:slots)).merge(
                        task_id: task.id, task_name: task.name, team_id: task.team.id, item_id: item.id, item_name: item.name, user_id: user.id,
                        user_name: user.full_name, unit: (balance&.unit if wanted[:amount]), slots: slots, ledger_id: ledger_id
                      ))
    end

    # Again under the gate: an inventory can stop being shared while the form is open.
    def visible!(user, task, item)
      raise Refused, "#{item.name} is no longer open to this team. Nothing was saved." unless item_for(user, task, item.id)
    end

    def normalise(params)
      amount = params[:amount].presence
      number = StockConsumption.parse_decimal(amount) if amount
      raise Refused, 'The amount is not a number. Nothing was saved.' if amount && !number

      slots = Array(params[:slots]).map(&:to_s).sort
      raise Refused, 'A slot in this form is not valid. Open it again. Nothing was saved.' unless slots.all?(/\A\d{1,18}(-\d{1,18}){3}\z/)
      raise Refused, 'The same slot was chosen twice. Nothing was saved.' if slots.map(&:to_i).uniq.size != slots.size

      { amount: number, slots: slots, outside_quantity: whole(params[:outside]), unknown_quantity: whole(params[:unknown]),
        emptied: ActiveModel::Type::Boolean.new.cast(params[:emptied]) == true }
        .merge(%i(comment recipient destination).index_with { |key| short_text(params[key]) })
    end

    def whole(value)
      return 0 if value.blank?
      raise Refused, 'A number in this form is not valid. Nothing was saved.' unless value.to_s.match?(/\A\d{1,18}\z/)

      value.to_i
    end

    def short_text(value)
      text = value.to_s.strip
      raise Refused, "A text in this form is longer than #{TEXT_LIMIT} characters. Nothing was saved." if text.size > TEXT_LIMIT

      text.presence
    end

    def check_amount!(item, balance, wanted)
      amount = wanted[:amount]
      places = wanted.values_at(:outside_quantity, :unknown_quantity)
      if amount.nil?
        raise Refused, 'The amount is missing. Nothing was saved.' if amount_required?(item)
        raise Refused, 'Without an amount no slot can be freed. Nothing was saved.' if wanted[:emptied] || wanted[:slots].any? || places.any?(&:positive?)

        return
      end
      raise Refused, "#{item.name} has no stock: leave the amount empty. Nothing was saved." unless balance
      raise Refused, 'The amount must be more than 0. Nothing was saved.' unless amount.positive?
      # up to 8 decimals in every inventory (core's stock precision; the column's decimals only say how many are shown)
      raise Refused, ::RepositoryStockValue.decimals_message unless ::RepositoryStockValue.decimals_allowed?(amount)
      if amount > balance.amount
        raise Refused, "There is only #{StockGuards.quantity(balance.amount, balance.unit)} of #{item.name}. Nothing was saved."
      end

      if counted?(balance.unit)
        raise Refused, "#{balance.unit}: whole numbers only. Nothing was saved." unless amount.frac.zero?
        raise Refused, 'Say for each container where it came from. Nothing was saved.' unless wanted[:slots].size + places.sum == amount
        raise Refused, 'A container is counted, not emptied. Nothing was saved.' if wanted[:emptied]
      elsif places.any?(&:positive?) || wanted[:slots].size > (wanted[:emptied] ? 1 : 0)
        raise Refused, 'A slot is only freed when the container is empty. Nothing was saved.'
      end
    end

    def assign!(user, task, item)
      row = ::MyModuleRepositoryRow.create!(my_module: task, repository_row: item, assigned_by: user)
      activity(:assign_repository_record, user, task.team, task, task.experiment.project,
               my_module: task.id, repository: item.repository_id, record_names: item.name)
      row
    end

    # Adds to (or, negative, takes from) the task's total. Returns the id of the ledger row it wrote.
    def change_total!(user, task, row, amount, comment)
      item = row.repository_row
      value_id = StockGuards.stock_value_id(item.id)
      before = row.stock_consumption.to_d
      recording { row.consume_stock(user, before + amount, comment, revision: StockGuards.revision(value_id)) }
      after = StockGuards.snapshot(value_id)
      activity(:task_inventory_item_stock_consumed, user, task.team, task, task.experiment.project,
               repository: item.repository_id, repository_row: item.id, stock_consumption_was: before, unit: after.unit || '',
               stock_consumption: before + amount, my_module: task.id, comment: comment)
      after.revision.to_i
    end

    def free_slot!(user, task, item, key)
      place = placements(item).find { |candidate| slot_key(candidate) == key }&.then do |candidate|
        ::StorageLocationRepositoryRow.kept.lock.find_by(id: candidate.id, repository_row_id: item.id, storage_location_id: candidate.storage_location_id)
      end
      unless place && slot_key(place) == key
        raise StockGate::StaleStock, "#{item.name} is no longer in the chosen slot: someone moved it meanwhile. Nothing was saved. Open the form again."
      end

      box = place.storage_location
      check_box!(user, task, box)
      slot = { location_id: box.id, box: box.name, position: place.metadata['position'], label: label(box, place.metadata['position']) }
      StockFromSlots.internal(place).discard || raise(Refused, 'The slot could not be freed. Nothing was saved.')
      activity(:storage_location_repository_row_deleted, user, box.team, box, nil,
               storage_location: box.id, user: user.id, repository_row: item.id, position: place.human_readable_position)
      slot
    end

    # Core's can_manage_storage_location_repository_rows? with the task's team in place of the team selected in the browser.
    def check_box!(user, task, box)
      return if box_readable?(user, task.team, box) && task.team.permission_granted?(user, ::TeamPermissions::STORAGE_LOCATION_CONTAINERS_MANAGE)

      raise Refused, "You cannot change the box #{box.name}. Nothing was saved."
    end

    # Core's can_read_storage_location? for a given team: a shared inventory does not share the boxes.
    def box_readable?(user, team, box)
      return false unless user

      root = box.root_storage_location
      read = root.container? ? ::TeamPermissions::STORAGE_LOCATION_CONTAINERS_READ : ::TeamPermissions::STORAGE_LOCATIONS_READ
      root.shared_with?(team) || (root.team_id == team.id && team.permission_granted?(user, read))
    end

    # --- undo --------------------------------------------------------------------------------------------------------------------

    # slots: [{ location_id, position: [row, column] }] where the containers are now; outside: how many are not in a box;
    # kept: how many are still in a slot the boxes show (only after "slot not known", which freed none).
    def undo!(user:, use:, reason:, comment: nil, slots: [], outside: 0, kept: 0)
      raise Refused, 'Choose why this use is undone. Nothing was saved.' unless %w(mistake returned).include?(reason)

      comment = short_text(comment)
      outside = whole(outside)
      kept = whole(kept)
      slots = slots.map { |slot| slot_param(slot) }
      StockGate.transaction do
        use = ItemUse.lock.find(use.id)
        if use.undone?
          # a repeat of the same undo (double click, retried request) gets the saved one; a different one is told, not ignored
          next use if same_undo?(use, reason, comment, slots, outside, kept)

          raise StockGate::StaleStock, "This use was already undone by #{use.undone_by_name} (#{use.undo_reason}) at " \
                                       "#{use.undone_at.strftime('%Y-%m-%d %H:%M')}. Your answer was not saved."
        end

        check_places!(use, slots.size + outside, kept)
        task = ::MyModule.find(use.task_id)
        item = ::RepositoryRow.find(use.item_id)
        visible!(user, task, item)
        if use.amount
          row = task.my_module_repository_rows.find_by!(repository_row_id: item.id)
          ledger_id = change_total!(user, task, row, -use.amount, ["Undo of a recorded use (#{reason})", comment].compact.join(': '))
        end
        filled = slots.map { |slot| fill_slot!(user, task, item, slot) }
        use.update!(undone_at: Time.current, undone_by_id: user.id, undone_by_name: user.full_name, undo_reason: reason, undo_comment: comment,
                    undo_slots: filled, undo_outside_quantity: outside, undo_kept_quantity: kept, undo_ledger_id: ledger_id)
        use
      end
    end

    def same_undo?(use, reason, comment, slots, outside, kept)
      saved = Array(use.undo_slots).map { |slot| [slot['location_id'].to_i, Array(slot['position']).map(&:to_i)] }.sort
      given = slots.map { |slot| [slot[:location_id].to_i, slot[:position]] }.sort
      use.undo_reason == reason && use.undo_comment.to_s == comment.to_s && saved == given &&
        use.undo_outside_quantity.to_i == outside && use.undo_kept_quantity.to_i == kept
    end

    # How many containers need a place when this use is undone.
    def places_to_fill(use)
      return 0 unless use.amount

      counted?(use.unit) ? use.amount.to_i : use.slots.size
    end

    def check_places!(use, placed, kept)
      raise Refused, 'Only a container whose slot was not known can still be in it. Nothing was saved.' if kept > use.unknown_quantity
      return if placed + kept == places_to_fill(use)

      raise Refused, "Say for each of the #{places_to_fill(use)} containers where it is now. Nothing was saved."
    end

    def fill_slot!(user, task, item, slot)
      box = ::StorageLocation.kept.lock('FOR SHARE').find_by(id: slot[:location_id], container: true)
      size = box&.grid_size
      row, column = slot[:position]
      unless size && slot[:position].size == 2 && row.between?(1, size[0]) && column.between?(1, size[1])
        raise Refused, 'That slot does not exist. Nothing was saved.'
      end

      check_box!(user, task, box)
      begin
        place = StockFromSlots.internal(::StorageLocationRepositoryRow.new(repository_row: item, storage_location: box, metadata: { position: [row, column] },
                                                                            created_by: user))
        place.save!
      rescue ActiveRecord::RecordInvalid
        raise StockGate::StaleStock, "#{label(box, [row, column])} is taken. Nothing was saved. Choose another slot."
      end
      activity(:storage_location_repository_row_created, user, box.team, box, nil,
               storage_location: box.id, user: user.id, repository_row: item.id, position: place.human_readable_position)
      { location_id: box.id, box: box.name, position: [row, column], label: label(box, [row, column]) }
    end

    def activity(type, user, team, subject, project, items)
      ::Activities::CreateActivityService.call(activity_type: type, owner: user, team: team, subject: subject, project: project, message_items: items)
    end
  end
end
