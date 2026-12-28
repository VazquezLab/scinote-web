# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # "Used..." in Notes, "Items used" and "Record use" on the task, Undo. The rules are in lib/openbench_task_layout/item_uses.rb.
  class ItemUsesController < ::ApplicationController
    before_action :load_task
    before_action :check_access
    before_action { response.headers['Cache-Control'] = 'no-store' }

    LIST_LIMIT = 200

    def index
      uses = ItemUse.where(task_id: @task.id).order(id: :desc)
      shown = params[:all] == '1' ? uses : uses.limit(LIST_LIMIT)
      items = ::RepositoryRow.where(id: shown.map(&:item_id)).index_by(&:id)
      render json: { total: uses.count, can_record: can_record?,
                     uses: shown.map { |use| use_json(use, items[use.item_id]) } }
    end

    def form
      return unless (item = load_item)

      render json: ItemUses.form(current_user, @task, item)
    end

    def create
      return unless (item = load_item)

      StockGate.request(self) do
        use = ItemUses.record!(user: current_user, task: @task, item: item, uuid: params[:uuid],
                               params: params.permit(:amount, :outside, :unknown, :emptied, :comment, :recipient, :destination, slots: []))
        render json: use_json(use, item)
      end
    end

    # Free slots of one box of the team (Undo, and containers returned through Consume).
    def slots
      box = ::StorageLocation.kept.find_by(id: params[:box], team: @task.team, container: true)
      box = nil if box && !ItemUses.box_readable?(current_user, @task.team, box) # as undo_form: a box the user may not see has no free slots
      render json: { free: box ? free_slots(box) : [] }
    end

    # The places a container can go back to: the slots it left, and the team's boxes.
    def undo_form
      freed = @use.slots.map do |slot|
        home = ::StorageLocation.kept.find_by(id: slot['location_id'])
        slot.slice('location_id', 'position', 'label').merge(free: home && ItemUses.box_readable?(current_user, @task.team, home) ? free_slots(home).any? { |free| free[:position] == slot['position'] } : false)
      end
      render json: { text: ItemUses.text(@use), item: @use.item_name, places: ItemUses.places_to_fill(@use), freed: freed, unknown: @use.unknown_quantity,
                     task: @task.id, boxes: ItemUses.boxes(current_user, @task.team) }
    end

    def undo
      StockGate.request(self) do
        slots = Array(params[:slots]).map { |slot| slot.permit(:location_id, position: []).to_h.symbolize_keys }
        use = ItemUses.undo!(user: current_user, use: @use, reason: params[:reason], comment: params[:comment], slots: slots, outside: params[:outside],
                                                                                             kept: params[:kept])
        render json: use_json(use, ::RepositoryRow.find_by(id: use.item_id))
      end
    end

    private

    # One of the two is enough for some uses; the form says when the other one is missing.
    def can_record?
      [{ assign: true, consume: false }, { assign: false, consume: true }].any? { |needs| ItemUses.missing_permission(current_user, @task, **needs).nil? }
    end

    def load_task
      @use = ItemUse.find_by(id: params[:use_id]) if params[:use_id]
      @task = ::MyModule.find_by(id: @use ? @use.task_id : params[:id])
      head :not_found unless @task && (@use || !params[:use_id])
    end

    def check_access
      return render_403 unless can_read_team?(@task.team)

      current_user.permission_team = @task.team # this request only (see mentions_controller.rb)
      render_403 unless can_read_my_module?(@task)
    end

    def load_item
      code = params[:item].to_s
      item = ItemUses.item_for(current_user, @task, code.base62_decode) if code.match?(/\A[0-9a-zA-Z]{1,10}\z/)
      head :not_found unless item
      item
    end

    def free_slots(box)
      (box.available_positions || {}).flat_map do |row, columns|
        columns.map { |column| { location_id: box.id, position: [row, column], label: ItemUses.label(box, [row, column]) } }
      end
    end

    def use_json(use, item)
      { id: use.id, item: use.item_id.base62_encode, name: item&.name || use.item_name, text: ItemUses.text(use), by: use.user_name,
        at: time(use.created_at), comment: use.comment, sent_to: [use.recipient, use.destination].compact.join(', ').presence,
        undone: (undone_json(use) if use.undone?),
        url: (main_app.repository_repository_row_path(item.repository_id, item.id) if item) }
    end

    def undone_json(use)
      { by: use.undone_by_name, at: time(use.undone_at), reason: use.undo_reason, comment: use.undo_comment,
        places: Array(use.undo_slots).pluck('label') +
                [("#{use.undo_outside_quantity} not in a box" if use.undo_outside_quantity.to_i.positive?),
                 ("#{use.undo_kept_quantity} still in its slot" if use.undo_kept_quantity.to_i.positive?)].compact }
    end

    def time(value) = I18n.l(value.in_time_zone, format: :full)
  end
end
