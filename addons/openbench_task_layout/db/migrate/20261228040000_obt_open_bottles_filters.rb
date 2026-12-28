# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# A shared saved filter "Open bottles" on every inventory with an "In use since" column (owner 2026-12-28); the daily in-use check
# adds it to inventories that get the column later (lib/openbench_task_layout/in_use.rb, ensure_open_filters!).
class ObtOpenBottlesFilters < ActiveRecord::Migration[8.1]
  def up
    require OpenbenchTaskLayout::Engine.root.join('lib/openbench_task_layout/in_use').to_s
    OpenbenchTaskLayout::InUse.ensure_open_filters!
  end

  def down
    # filters are shared views people may have adjusted: left in place
  end
end
