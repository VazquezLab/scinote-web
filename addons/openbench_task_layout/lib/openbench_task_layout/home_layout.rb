# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # The order of the blocks on Home and on the Lab tab, per user and per tab (owner 2026-12-31; plan .trial/plans/home-layout/plan-v9.md).
  # Stored in core's user_settings (no unique (user_id, key) index there, so writes run under the user's row lock and leave one row).
  # The shared Extends::DEFAULT_DASHBOARD_CONFIGURATION is never changed: Home renders request-local copies (`widgets`).
  module HomeLayout
    KEYS = { 'home' => 'obt_home_layout_home', 'lab' => 'obt_home_layout_lab' }.freeze
    LAB_IDS = %w(quick needs_action low_stock used dates equipment).freeze
    HOME_PARTIAL_IDS = {
      'dashboards/current_tasks' => 'current_tasks', 'dashboards/calendar' => 'calendar', 'dashboards/recent_work' => 'recent_work',
      'openbench_task_layout/activity_heatmap_widget' => 'activity_heatmap'
    }.freeze
    MAX_ENTRIES = 20
    MAX_ID_LENGTH = 40

    class Invalid < StandardError; end

    module_function

    def tab?(tab) = KEYS.key?(tab.to_s)

    # Home: the visible dashboard widgets in core's default order (by position); a widget the add-on does not know gets an id from its
    # partial name, so a widget added upstream still takes part.
    def home_entries
      ::Extends::DEFAULT_DASHBOARD_CONFIGURATION.select { |w| w[:visible] }.sort_by { |w| w[:position].to_i }
    end

    def home_id(widget) = HOME_PARTIAL_IDS[widget[:partial]] || widget[:partial].to_s.tr('/', '_')

    def default_ids(tab) = tab.to_s == 'home' ? home_entries.map { |w| home_id(w) } : LAB_IDS

    # Lab: Equipment is only shown while equipment booking is on (HomeDashboards::Lab#bookings).
    def visible_ids(tab)
      return default_ids('home') if tab.to_s == 'home'

      ::Repository.equipment_booking_enabled? ? LAB_IDS : LAB_IDS - %w(equipment)
    end

    # Known ids in the stored order, unknown and duplicate ids dropped, missing ids appended in their default relative order. A malformed
    # stored value gives the default order.
    def normalize(tab, stored)
      defaults = default_ids(tab)
      order = stored.is_a?(Hash) ? (stored['order'] || stored[:order]) : nil
      order = [] unless order.is_a?(Array) && order.all?(String)
      kept = order.uniq & defaults
      kept + (defaults - kept)
    end

    def settings(user, tab) = user.user_settings.where(key: KEYS.fetch(tab.to_s))

    def stored_order(user, tab)
      normalize(tab, settings(user, tab).order(updated_at: :desc, id: :desc).first&.value)
    end

    # The order to render: stored order, filtered to what is visible now.
    def order(user, tab) = stored_order(user, tab) & visible_ids(tab)

    # Slots of currently absent ids stay where they are; the other slots are filled, in order, with the submitted visible ids.
    def merge(stored, visible_order, visible)
      queue = visible_order.dup
      stored.map { |id| visible.include?(id) ? queue.shift : id }
    end

    def well_formed?(submitted)
      submitted.is_a?(Array) && submitted.size <= MAX_ENTRIES && submitted.all? { |id| id.is_a?(String) && id.length <= MAX_ID_LENGTH }
    end

    # The request body must be exactly the currently visible ids, each once (a page opened before Equipment's visibility changed is
    # refused, and the client reloads). `visible` is read once, under the lock, and used for the merge too.
    def validate!(submitted, visible)
      raise Invalid unless well_formed?(submitted) && submitted.size == submitted.uniq.size && submitted.sort == visible.sort

      submitted
    end

    def save!(user, tab, submitted)
      raise Invalid unless well_formed?(submitted)

      user.with_lock do
        visible = visible_ids(tab)
        validate!(submitted, visible)
        rows = settings(user, tab).order(updated_at: :desc, id: :desc).to_a
        merged = merge(normalize(tab, rows.first&.value), submitted, visible)
        row = rows.shift || user.user_settings.new(key: KEYS.fetch(tab.to_s))
        row.update!(value: { 'v' => 1, 'order' => merged })
        ::UserSetting.where(id: rows.map(&:id)).delete_all if rows.any?
      end
    end

    def reset!(user, tab)
      user.with_lock { settings(user, tab).delete_all }
    end

    # Request-local copies of the visible dashboard widgets in the user's order: `position` is the index, `obt_id` the block id.
    def widgets(user)
      entries = home_entries.to_h { |w| [home_id(w), w] }
      order(user, 'home').each_with_index.map do |id, index|
        entries.fetch(id).deep_dup.merge(position: index + 1, obt_id: id)
      end
    end
  end
end
