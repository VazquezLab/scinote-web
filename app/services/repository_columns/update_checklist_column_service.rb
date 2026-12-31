# frozen_string_literal: true

module RepositoryColumns
  class UpdateChecklistColumnService < RepositoryColumns::ColumnService
    def initialize(user:, team:, column:, params:)
      super(user: user, repository: column.repository, team: team, column_name: nil)
      @column = column
      @params = params
    end

    def call
      return self unless valid?

      # Items first, then the column (its nested-menu tree is validated against the new options), all in one transaction, the column
      # locked; options sent with their id keep their row when renamed (fork: OptionItemsSync).
      ActiveRecord::Base.transaction do
        @column.lock!
        planned, apply = OptionItemsSync.plan(@column, @params[:repository_checklist_items_attributes].to_a, RepositoryChecklistItem, @user)
        if planned > Constants::REPOSITORY_CHECKLIST_ITEMS_PER_COLUMN
          @errors[:repository_column] = { repository_checklist_items: 'too many items' }
          raise ActiveRecord::Rollback
        end
        renamed = apply.call
        @column.reload # the new/deleted/renamed options and a pruned tree (still locked: same transaction)
        rename_tree_leaves(renamed)
        unless @column.update(@params.slice(:name, :metadata, :description, :wrap, :width))
          @errors[:repository_column] = @column.errors.messages
          raise ActiveRecord::Rollback
        end
      rescue ActiveRecord::RecordInvalid => e
        @errors[:repository_column] = { repository_checklist_item: e.message }

        raise ActiveRecord::Rollback
      end
      log_activity(:edit_column_inventory) if valid?

      self
    end

    private

    # A renamed option keeps its place in the nested menu.
    def rename_tree_leaves(renamed)
      return if renamed.blank? || @column.tree.blank?

      walk = lambda do |groups|
        Array(groups).map do |g|
          g.merge('items' => Array(g['items']).map { |label| renamed.fetch(label, label) }).tap do |h|
            h['groups'] = walk.call(g['groups']) if g['groups']
          end
        end
      end
      @column.tree = walk.call(@column.tree)
    end
  end
end
