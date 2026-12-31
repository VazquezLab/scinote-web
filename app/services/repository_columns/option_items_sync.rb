# frozen_string_literal: true

module RepositoryColumns
  # Applies the options sent by Manage columns to a list or checklist column (fork, owner 2026-12-31). An option sent with its `id`
  # keeps its row (and anything attached to it, e.g. its ontology ID) even when renamed; options without an id match an existing option
  # by text, as before; existing options not sent are deleted; the rest are created. Renames go through a temporary label so two options
  # never collide mid-way. Call inside the caller's transaction, with the column locked.
  module OptionItemsSync
    module_function

    # Returns [planned_count, apply_lambda]: the caller checks the cap with planned_count, then calls apply, which returns
    # { old label => new label } of the renamed options.
    def plan(column, sent, klass, user)
      existing = klass.where(repository_column_id: column.id).to_a
      by_id = existing.index_by(&:id)
      kept = {}
      renames = []
      creates = []
      seen = {}
      Array(sent).each do |attrs|
        attrs = attrs.to_h.stringify_keys
        text = attrs['data'].to_s
        next if seen[text] # the same label twice: kept once (as core did)

        seen[text] = true
        option = by_id[attrs['id'].to_s[/\A\d+\z/]&.to_i]
        option ||= existing.detect { |o| !kept[o.id] && o.data == text }
        if option && !kept[option.id]
          kept[option.id] = true
          renames << [option, text] if option.data != text
        else
          creates << text
        end
      end
      deletes = existing.reject { |o| kept[o.id] }
      renamed = renames.to_h { |option, text| [option.data, text] } # old label -> new label, taken before anything changes
      apply = lambda do
        deletes.each(&:destroy!)
        renames.each { |option, _| option.update_columns(data: "__obt_rename_#{option.id}") }
        renames.each { |option, text| option.update!(data: text, last_modified_by: user) }
        creates.each { |text| klass.create!(repository_column: column, data: text, created_by: user, last_modified_by: user) }
        renamed
      end
      [existing.size - deletes.size + creates.size, apply]
    end
  end
end
