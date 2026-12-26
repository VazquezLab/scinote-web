# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require_relative 'stock_gate'

module OpenbenchTaskLayout
  # Items, tasks and everything containing them cannot be deleted once stock was consumed (a ledger row written by a task) or a use was recorded, also after
  # the consumption was set back to 0 or the item unassigned. Archive them instead. Inventory snapshots are exempt.
  # The whole scope is checked under the gate before anything is changed, logged or purged.
  module DeleteGuards
    ITEM_HISTORY = <<~SQL.squish
      EXISTS (SELECT 1 FROM repository_cells c JOIN repository_ledger_records l ON l.repository_stock_value_id = c.value_id
              WHERE c.repository_row_id = repository_rows.id AND c.value_type = 'RepositoryStockValue'
                AND l.reference_type = 'MyModuleRepositoryRow')
      OR EXISTS (SELECT 1 FROM my_module_repository_rows m
                 WHERE m.repository_row_id = repository_rows.id AND m.stock_consumption <> 0)
      OR EXISTS (SELECT 1 FROM obt_item_uses x WHERE x.item_id = repository_rows.id)
    SQL
    TASK_HISTORY = <<~SQL.squish
      EXISTS (SELECT 1 FROM repository_ledger_records l WHERE l.reference_type = 'MyModuleRepositoryRow'
                AND l.my_module_references->>'my_module_id' = my_modules.id::text)
      OR EXISTS (SELECT 1 FROM my_module_repository_rows m WHERE m.my_module_id = my_modules.id
                   AND (m.stock_consumption <> 0 OR EXISTS (SELECT 1 FROM repository_ledger_records l
                        WHERE l.reference_type = 'MyModuleRepositoryRow' AND l.reference_id = m.id)))
      OR EXISTS (SELECT 1 FROM obt_item_uses x WHERE x.task_id = my_modules.id)
    SQL
    LIVE_ITEMS = "repository_rows.repository_id IN (SELECT id FROM repositories WHERE type IS DISTINCT FROM 'RepositorySnapshot')"

    module_function

    def check_items!(scope, prefix = nil)
      refuse!(::RepositoryRow.unscoped.where(id: scope.unscope(:order).select(:id)).where(LIVE_ITEMS).where(ITEM_HISTORY), prefix)
    end

    def check_tasks!(scope, prefix = nil)
      refuse!(::MyModule.unscoped.where(id: scope.unscope(:order).select(:id)).where(TASK_HISTORY), prefix)
    end

    def refuse!(records, prefix)
      StockGate.take!
      names = records.order(:id).limit(6).pluck(:name)
      return if names.empty?

      list = names.first(5).join(', ')
      list += ' and others' if names.size > 5
      raise StockGate::Refused, "#{"#{prefix} cannot be deleted: " if prefix}#{list} #{names.one? ? 'has' : 'have'} stock or use history; " \
                                'keep it archived. Nothing was deleted.'
    end

    def items_of(repositories) = ::RepositoryRow.unscoped.where(repository_id: repositories)
    def inventory!(id, name) = check_items!(items_of([id]), "Inventory #{name}")

    def tasks!(projects_or_experiments, label)
      experiments = if projects_or_experiments.klass == ::Project
                      ::Experiment.unscoped.where(project_id: projects_or_experiments.select(:id))
                    else
                      projects_or_experiments
                    end
      check_tasks!(::MyModule.unscoped.where(experiment_id: experiments.select(:id)), label)
    end

    def team!(team)
      label = "Team #{team.name}"
      tasks!(::Project.unscoped.where(team_id: team.id), label)
      check_items!(items_of(::Repository.unscoped.where(team_id: team.id).where.not(type: 'RepositorySnapshot').select(:id)), label)
    end

    CHECKS = {
      'RepositoryRow' => ->(r) { check_items!(::RepositoryRow.unscoped.where(id: r.id)) },
      'RepositoryCell' => lambda { |c|
        check_items!(::RepositoryRow.unscoped.where(id: c.repository_row_id)) if c.value_type == 'RepositoryStockValue'
      },
      'RepositoryStockValue' => lambda { |v|
        rows = ::RepositoryCell.where(value_type: 'RepositoryStockValue', value_id: v.id).select(:repository_row_id)
        check_items!(::RepositoryRow.unscoped.where(id: rows))
      },
      'RepositoryColumn' => lambda { |c|
        check_items!(items_of([c.repository_id]), "Column #{c.name}") if c.data_type == 'RepositoryStockValue'
      },
      'Repository' => ->(r) { inventory!(r.id, r.name) },
      'MyModule' => ->(t) { check_tasks!(::MyModule.unscoped.where(id: t.id)) },
      'Experiment' => ->(e) { tasks!(::Experiment.unscoped.where(id: e.id), "Experiment #{e.name}") },
      'Project' => ->(p) { tasks!(::Project.unscoped.where(id: p.id), "Project #{p.name}") },
      'Team' => ->(t) { team!(t) }
    }.freeze

    module DeleteRecords
      def delete_records
        DeleteGuards.check_items!(@repository.repository_rows.where(id: selected_params)) if selected_params
        super
      end
    end

    module DeleteInventory
      def destroy
        DeleteGuards.inventory!(@repository.id, @repository.name)
        super
      end
    end

    # The background job that empties a discarded inventory: checked again, and the inventory comes back if it is now protected.
    module DiscardedInventory
      def destroy_discarded_without_delay(discarded_by_id = nil)
        return super unless is_a?(::Repository)

        StockGate.as_job(discarded_by_id) do
          StockGate.transaction { super }
        rescue StockGate::Refused => e
          kept = ::RepositoryBase.unscoped.find_by(id: id)
          kept.undiscard if kept&.discarded?
          Rails.logger.error("[obt] inventory #{id} not deleted: #{e.message}")
        end
      end
    end

    module TeamData
      def delete_team_data(team)
        StockGate.defer_purges do
          StockGate.transaction do
            DeleteGuards.team!(team)
            super
          end
        end
      end
    end

    def self.install!
      CHECKS.each do |name, check|
        model = name.constantize
        next if model.instance_variable_defined?(:@obt_delete_guard)

        model.instance_variable_set(:@obt_delete_guard, true)
        model.before_destroy(prepend: true) do
          DeleteGuards.instance_exec(self, &check)
          # Links added since this object loaded them must be removed (and recorded) too: the cascade reads them again.
          %i(my_module_repository_rows child_connections parent_connections).each do |name|
            association(name).reset if self.class.reflect_on_association(name)
          end
        end
      end
      over = ->(target, mod) { target.prepend(mod) unless target < mod }
      over.call(::RepositoryRowsController, DeleteRecords)
      over.call(::RepositoriesController, DeleteInventory)
      over.call(::RepositoryBase, DiscardedInventory)
      over.call(::UserDataDeletion.singleton_class, TeamData)

      StockGate.wrap(::RepositoryRowsController, :create, :update, :delete_records)
      StockGate.wrap(::RepositoriesController, :destroy)
      StockGate.wrap(::RepositoryColumnsController, :destroy)
      StockGate.wrap(::Users::Settings::TeamsController, :destroy)
      StockGate.wrap(::Api::V1::InventoriesController, :destroy)
      StockGate.wrap(::Api::V1::InventoryColumnsController, :create, :destroy)
      StockGate.wrap(::Api::V1::InventoryItemsController, :create, :update, :destroy)
    end
  end
end
