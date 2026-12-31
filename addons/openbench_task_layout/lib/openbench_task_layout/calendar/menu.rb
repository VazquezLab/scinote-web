# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  module Calendar
    # SciNote's left menu calls private methods named left_menu_*_extension (LeftMenuBarHelper#left_menu_elements).
    module Menu
      def self.install!
        ::LeftMenuBarHelper.module_eval do
          private

          def left_menu_calendar_extension(menu)
            bookings = menu.index { |entry| entry[:url] == equipment_bookings_path }
            menu.insert(bookings ? bookings + 1 : menu.size,
                        { url: '/obt/calendar', name: I18n.t('obt_calendar.menu'), icon: 'sn-icon-calendar',
                          active: controller_path == 'openbench_task_layout/calendar' })
          end
        end
      end
    end
  end
end
