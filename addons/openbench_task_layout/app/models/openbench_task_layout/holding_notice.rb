# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # One reminder or daily summary of the mail-in box that was claimed (holding_box.rb). The unique key makes each send happen once.
  class HoldingNotice < ::ApplicationRecord
    self.table_name = 'obt_holding_notices'
  end
end
