# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require_relative 'stock_gate'

module OpenbenchTaskLayout
  # Every removed item-task assignment and parent-child item link leaves one row in obt_link_history (names, consumption, who, how),
  # written in the same transaction from the freshly locked link, never from the object in memory. Model: app/models/.../link_history.rb.
  # Relies on core removing these links with destroy / destroy_all only (test/inventory_guards_check.rb scans for delete_all).
  module LinkHistoryHooks
    extend ActiveSupport::Concern

    included do
      before_destroy(prepend: true) do
        StockGate.take!
        @obt_removed_link = self.class.unscoped.lock.find_by(id: id)&.then do |link|
          # the cascade is only known to the object being destroyed, not to the fresh copy
          LinkHistoryHooks.describe(link, task_deleted: destroyed_by_association&.active_record == ::MyModule)
        end
      end
      after_destroy do
        LinkHistory.insert(@obt_removed_link, unique_by: %i(kind removed_id)) if @obt_removed_link
        @obt_removed_link = nil
      end
    end

    module_function

    def describe(link, task_deleted: false)
      user, source = StockGate.actor
      assignment = link.is_a?(::MyModuleRepositoryRow)
      item = ::RepositoryRow.unscoped.find_by(id: assignment ? link.repository_row_id : link.parent_id)
      child = ::RepositoryRow.unscoped.find_by(id: link.child_id) unless assignment
      {
        kind: assignment ? 'assignment' : 'parent_child', removed_id: link.id,
        **(assignment ? ItemMentions.task_facts(link.my_module_id) : { task_id: nil, task_name: nil, team_id: ::RepositoryBase.unscoped.where(id: (child || item)&.repository_id).pick(:team_id) }),
        task_deleted: (task_deleted if assignment),
        item_id: item&.id, item_name: item&.name,
        inventory_name: item && ::RepositoryBase.unscoped.where(id: item.repository_id).pick(:name),
        child_item_id: child&.id, child_item_name: child&.name,
        consumption: (link.stock_consumption.to_d if assignment),
        user_id: user&.id, user_name: user&.full_name, source: source, created_at: Time.current
      }
    end

    def self.install!
      [::MyModuleRepositoryRow, ::RepositoryRowConnection].each do |model|
        model.include(LinkHistoryHooks) unless model < LinkHistoryHooks
      end
    end
  end
end
