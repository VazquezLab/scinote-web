# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # The clock of a mail-in box placement whose item was replaced in place (the placement keeps its created_at; holding_box.rb).
  class HoldingClock < ::ApplicationRecord
    self.table_name = 'obt_holding_clocks'
  end
end
