# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # One item's "Monitor stock" switch (lib/openbench_task_layout/monitoring.rb). No row = monitored.
  class ItemMonitoring < ::ApplicationRecord
    self.table_name = 'obt_item_monitoring'
  end
end
