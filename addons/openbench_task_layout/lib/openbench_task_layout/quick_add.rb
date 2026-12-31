# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require_relative 'item_uses'
require_relative 'item_owner'
require_relative 'in_use'

module OpenbenchTaskLayout
  # The Lab view's quick widget (home_controller.rb): an item as a template, and "quick add" = one new item with its values, parent
  # links and box place, all or nothing under the stock gate. The permission checks and activities repeat core's controllers
  # (repository_rows, repository_row_connections, storage_location_repository_rows): CHECK ON EVERY SCINOTE UPGRADE.
  module QuickAdd
    Refused = StockGate::Refused
    TYPES = { 'RepositoryTextValue' => 'text', 'RepositoryNumberValue' => 'number', 'RepositoryListValue' => 'list',
              'RepositoryChecklistValue' => 'checklist', 'RepositoryStatusValue' => 'status', 'RepositoryDateValue' => 'date',
              'RepositoryDateTimeValue' => 'datetime' }.freeze
    # never copied from a template: they describe the old container, not the new one
    NOT_COPIED = %w(date datetime status).freeze
    NUMBER = /\A-?\d{1,20}(\.\d{1,20})?([eE]-?\d{1,3})?\z/
    AMOUNT = /\A\d{1,20}(\.\d{1,20})?\z/

    module_function

    def can?(permission, user, object) = ItemUses.can?(permission, user, object)

    # The columns the form offers. Owner and "In use since / by" are set by SciNote, not typed.
    def columns(repository)
      skip = [ItemOwner.column(repository), InUse.since_column(repository), InUse.by_column(repository)].compact.map(&:id)
      repository.repository_columns.where(data_type: TYPES.keys).order(:id).reject { |column| skip.include?(column.id) }
    end

    def status_column?(column, type) = type == 'status' || column.name.to_s.squish.casecmp?('status')

    def options(column, type)
      case type
      when 'list' then column.repository_list_items.order(:id).map { |i| [i.id, i.data] }
      when 'checklist' then column.repository_checklist_items.order(:id).map { |i| [i.id, i.data] }
      when 'status' then column.repository_status_items.order(:id).map { |i| [i.id, "#{i.icon} #{i.status}"] }
      end
    end

    def stock_column(repository) = repository.has_stock_management? ? repository.repository_stock_column : nil

    # --- reading -----------------------------------------------------------------------------------------------------------------

    def schema(user, team, repository)
      column = stock_column(repository)
      { id: repository.id, name: repository.name, can_create: can?(:create_repository_rows, user, repository),
        columns: columns(repository).map { |c| { id: c.id, name: c.name, type: TYPES[c.data_type], options: options(c, TYPES[c.data_type]) } },
        stock: column && { manageable: can?(:manage_repository_stock, user, repository),
                           units: column.repository_stock_unit_items.order(:id).map { |u| [u.id, u.data, ItemUses.counted?(u.data)] } },
        boxes: boxes(user, team).map do |box|
          { id: box.id, name: box.name, grid: box.with_grid?, free: ItemUses.free_slots(box).map { |s| s.slice(:position, :label) } }
        end }
    end

    # Boxes (with or without a grid) this person may place items in, in the selected team.
    def boxes(user, team)
      return [] unless ::StorageLocation.storage_locations_enabled?

      ::StorageLocation.kept.where(container: true).merge(::StorageLocation.where(team: team).or(::StorageLocation.where(id: ::StorageLocation.shared_with_team(team))))
                       .order(:name, :id).select { |box| box_allowed?(user, box) }
    end

    def box_allowed?(user, box) = can?(:read_storage_location, user, box) && can?(:manage_storage_location_repository_rows, user, box)

    def same_name(repository, name)
      name = name.to_s.strip
      return [] if name.empty?

      repository.repository_rows.where(archived: false).where('LOWER(TRIM(repository_rows.name)) = LOWER(?)', name).order(:id).limit(5)
    end

    # What the form copies from an existing item, and what the stock widget needs to know about it.
    def template(user, team, item, readable_ids)
      repository = item.repository
      column = stock_column(repository)
      cells = item.repository_cells.includes(:value).to_a.index_by(&:repository_column_id)
      values = columns(repository).each_with_object({}) do |col, out|
        type = TYPES[col.data_type]
        value = cells[col.id]&.value
        next if value.nil? || NOT_COPIED.include?(type) || status_column?(col, type)

        out[col.id] = case type
                      when 'list' then value.repository_list_item_id
                      when 'checklist' then value.repository_checklist_items.map(&:id)
                      when 'number' then value.data.to_s('F').sub(/\.0\z/, '')
                      else value.data
                      end
      end
      stock = column && item.repository_stock_value
      places = ::StorageLocationRepositoryRow.kept.where(repository_row_id: item.id).includes(:storage_location).order(:id).to_a
      { values: values, unit_item_id: stock&.repository_stock_unit_item_id,
        low_stock_threshold: (::RepositoryStockValue.format_amount(stock.low_stock_threshold) if stock&.low_stock_threshold),
        box_id: places.map(&:storage_location).find { |box| box && !box.discarded? && box_allowed?(user, box) }&.id,
        in_slots: ItemUses.placements(item).any?, parents: parents(user, item, readable_ids),
        stock: { column: !column.nil?, manageable: !column.nil? && can?(:manage_repository_stock, user, repository), exists: !stock.nil? } }
    end

    # Only links this person may make again: both inventories.
    def parents(user, item, readable_ids)
      return [] unless can?(:connect_repository_rows, user, item.repository)

      ::RepositoryRow.where(id: item.parent_connections.select(:parent_id), repository_id: readable_ids, archived: false)
                     .includes(:repository).order(:id)
                     .select { |parent| can?(:connect_repository_rows, user, parent.repository) }
                     .map { |parent| { id: parent.id, name: parent.name, code: parent.code, inventory: parent.repository.name } }
    end

    # --- saving ------------------------------------------------------------------------------------------------------------------

    def refuse!(text) = raise(Refused, "#{text} Nothing was saved.")

    # repository: one of the readable inventories of the selected team. Call inside StockGate.request.
    def create!(user:, team:, repository:, readable_ids:, name:, cells:, stock:, parent_ids:, location:)
      StockGate.transaction do
        refuse!('This inventory cannot take new items now.') if repository.archived? || repository.repository_snapshots.provisioning.any?
        refuse!('You cannot add items to this inventory.') unless can?(:create_repository_rows, user, repository)

        values = cell_values(repository, cells)
        stock = stock_value(user, repository, stock)
        parents = parent_rows(user, repository, readable_ids, parent_ids)
        box, positions = place(user, team, repository, location, stock)
        values[stock_column(repository).id.to_s] = stock if stock

        row = create_row(user, repository, name, values)
        activity(:create_item_inventory, user, repository.team, row, repository_row: row.id, repository: repository.id)
        link_parents(user, repository, row, parents)
        put(user, box, positions, row) if box
        row
      end
    rescue Refused
      raise
    rescue ActiveRecord::RecordInvalid => e
      refuse!("#{e.record&.errors&.full_messages&.join(', ').presence || 'A value is not valid'}.")
    rescue ActiveRecord::RecordNotFound, ArgumentError, TypeError, RangeError # Date::Error is an ArgumentError
      refuse!('A value is not valid.')
    end

    # { "column id" => payload } for core's create service.
    def cell_values(repository, cells)
      return {} if cells.blank?
      refuse!('The values are not valid.') unless cells.respond_to?(:each_pair)

      offered = columns(repository).index_by { |c| c.id.to_s }
      cells.each_pair.with_object({}) do |(key, raw), out|
        next if raw.nil? || raw == '' || raw == []

        column = offered[key.to_s] or refuse!('A column in this form is not part of the inventory. Open it again.')
        out[key.to_s] = payload(column, TYPES[column.data_type], raw)
      end
    end

    def payload(column, type, raw)
      wrong = -> { refuse!("\"#{column.name}\": this value is not valid.") }
      if type == 'checklist'
        ids = Array(raw).map(&:to_s).uniq
        wrong.call unless (ids - options(column, type).map { |id, _| id.to_s }).empty?
        return ids.map(&:to_i)
      end
      wrong.call unless raw.is_a?(String) || raw.is_a?(Numeric)

      text = raw.to_s
      case type
      when 'text' then text
      when 'number' then text.strip.match?(NUMBER) ? text.strip : wrong.call
      when 'list', 'status' then options(column, type).any? { |id, _| id.to_s == text } ? text.to_i : wrong.call
      when 'date' then text.match?(/\A\d{4}-\d{2}-\d{2}\z/) && Date.iso8601(text) ? text : wrong.call
      when 'datetime' then text.match?(/\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}\z/) && DateTime.iso8601(text) ? text.tr('T', ' ') : wrong.call
      end
    end

    # nil when no amount was entered (then the new item has no stock, and unit and threshold are not kept).
    def stock_value(user, repository, stock)
      amount = stock && stock[:amount].to_s.strip
      return if amount.blank?

      column = stock_column(repository) or refuse!('This inventory has no stock.')
      refuse!('You cannot set stock in this inventory.') unless can?(:manage_repository_stock, user, repository)
      refuse!('The amount must be a number, 0 or more.') unless amount.match?(AMOUNT)

      threshold = stock[:low_stock_threshold].to_s.strip.presence
      refuse!('The low-stock threshold must be a number, 0 or more.') if threshold && !threshold.match?(AMOUNT)
      refuse!(::RepositoryStockValue.decimals_message.delete_suffix(' Nothing was saved.')) unless [amount, threshold].all? { |v| ::RepositoryStockValue.decimals_allowed?(v) }

      unit = column.repository_stock_unit_items.find_by(id: stock[:unit_item_id].to_s[/\A\d{1,18}\z/]) or refuse!('Choose a stock unit.')
      ActiveSupport::HashWithIndifferentAccess.new(amount: amount, unit_item_id: unit.id, low_stock_threshold: threshold)
    end

    def parent_rows(user, repository, readable_ids, parent_ids)
      ids = Array(parent_ids).map(&:to_s).uniq
      return [] if ids.empty?

      parents = ::RepositoryRow.where(id: ids.grep(/\A\d{1,18}\z/), repository_id: readable_ids, archived: false).includes(:repository).to_a
      refuse!('A parent item is not available.') unless parents.size == ids.size
      refuse!('You cannot link items of these inventories.') unless ([repository] + parents.map(&:repository)).uniq.all? { |r| can?(:connect_repository_rows, user, r) }

      parents
    end

    # [box, positions] or [nil, nil]. positions: [[row, column]] for a grid box, [nil] for a box without a grid.
    def place(user, team, repository, location, stock)
      return [nil, nil] if location.blank? || location[:storage_location_id].blank?

      box = boxes(user, team).find { |b| b.id.to_s == location[:storage_location_id].to_s } or refuse!('This box is not available.')
      positions = Array(location[:positions])
      if box.with_grid?
        positions = positions.map { |p| Array(p).map { |n| n.to_s[/\A\d{1,6}\z/]&.to_i } }
        free = ItemUses.free_slots(box).pluck(:position)
        refuse!('Choose one or more slots.') if positions.empty?
        refuse!('A chosen slot is taken or does not exist.') unless positions.uniq.size == positions.size && (positions - free).empty?
      else
        refuse!('This box has no slots.') if positions.any?
        positions = [nil]
      end

      column = stock_column(repository)
      if column
        refuse!('An item placed in a box needs a stock amount and unit.') unless stock
        unit = column.repository_stock_unit_items.find(stock[:unit_item_id])
        if box.with_grid? && ItemUses.counted?(unit.data) && BigDecimal(stock[:amount]) < positions.size
          refuse!("#{positions.size} slots were chosen but the stock is only #{stock[:amount]} #{unit.data}.")
        end
      end
      [box, positions]
    end

    def create_row(user, repository, name, values)
      service = ::RepositoryRows::CreateRepositoryRowService.call(repository: repository, user: user,
                                                                  params: { repository_row: { name: name.to_s.strip }, repository_cells: values })
      refuse!("#{service.errors.values.flatten.join(', ')}.") unless service.succeed?

      service.repository_row
    end

    def link_parents(user, repository, row, parents)
      return if parents.empty?

      parents.each do |parent|
        row.parent_connections.create!(parent: parent, created_by: user, last_modified_by: user)
        activity(:inventory_item_relationships_linked, user, repository.team, repository,
                 repository: repository.id, repository_row: row.id, repository_row_linked: parent.id, relationship_type: 'parent')
      end
      row.save!
    end

    def put(user, box, positions, row)
      placed = positions.map do |position|
        ::StorageLocationRepositoryRow.create!(repository_row: row, storage_location: box, metadata: position ? { position: position } : {}, created_by: user)
      end
      activity(:storage_location_repository_row_created, user, box.team, box,
               storage_location: box.id, user: user.id, repository_row: row.id, position: placed.map(&:human_readable_position).join(', '))
    end

    def activity(type, user, team, subject, items)
      ::Activities::CreateActivityService.call(activity_type: type, owner: user, team: team, subject: subject, message_items: items)
    end
  end
end
