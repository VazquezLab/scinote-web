# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Fixes for SciNote's inventory import (core RepositoryImportParser::Importer, app/utilities/repository_import_parser/importer.rb).
  # Installed from the engine's to_prepare block, so they are re-applied after every code reload. CHECK ON EVERY SCINOTE UPGRADE:
  # they depend on Importer#run (no arguments, returns the result already serialized by import_rows!), on the preview flag
  # being @preview, on Importer#import_row returning nil when it rolled its row back, and on @columns holding the mapped
  # RepositoryColumn objects that Repository{Stock,List,Status,Checklist}Value.import_from_text read their options from.
  module InventoryImport
    # An import preview must not persist anything. Core previews by running the real import code, and
    # Repository{Stock,List,Status,Checklist}Value.import_from_text SAVE a new stock unit / list item / status / checklist item
    # for a label the column does not have yet. Run the whole preview in a transaction (a savepoint inside a caller's
    # transaction) and roll it back. The preview result is serialized before the rollback, so it still shows the new labels.
    module PreviewRollback
      def run
        return super unless @preview

        result = nil
        ::ActiveRecord::Base.transaction(requires_new: true) do
          result = super()
          raise ::ActiveRecord::Rollback
        end
        result
      end
    end

    # When the confirmed import rolls a row back (for example a malformed value in a later column), a stock unit / list item /
    # status / checklist item that row created is rolled back too, but stays cached, unsaved, on the mapped column. Later rows
    # would then reuse that phantom option (an existing item's update fails and is silently skipped). Drop the cached options
    # after such a row, so the next row reads them from the database again. (Before the preview stopped persisting new labels,
    # the preview had always saved them first, which hid this.)
    module RolledBackRowReset
      private

      def import_row(*)
        result = super
        @columns.each { |column| column&.reload } if result.nil?
        result
      end
    end

    def self.install!
      importer = ::RepositoryImportParser::Importer
      importer.prepend(PreviewRollback) unless importer < PreviewRollback
      importer.prepend(RolledBackRowReset) unless importer < RolledBackRowReset
    end
  end
end
