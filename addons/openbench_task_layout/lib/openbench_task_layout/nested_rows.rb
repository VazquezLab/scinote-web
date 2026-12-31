# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require_relative 'vials'

module OpenbenchTaskLayout
  # Nested rows (owner 2026-12-30; plan .trial/plans/nested-rows/plan-v2.md, Gemini r1 adopted): cell lines with their lots.
  # - Cell_Lines (OBT_LINE_INVENTORIES) get two read-only computed columns, Vials and Passages, sortable on the server, and the table can
  #   expand a line into its lots (non-selectable detail rows, data from /obt/vials?nested=1).
  # - Cell_Lots (OBT_LOT_INVENTORIES) get a read-only, sortable Parent line column.
  # Computed on every read, nothing stored. Counting: a line's lots are the lots linked to it as a parent plus their lot descendants
  # (aliquots), each once; a lot whose lot chain leads to more than one line is POOLED: listed under each of its lines but counted in
  # none of the totals; archived lots, archived/discarded inventories and inventories the user cannot read are left out. Only stock in
  # vials is counted (as on the item card). Passages: numbers in the Passage column ("P5", "p05", "5", "P1.5"); other text is ignored.
  module NestedRows
    PASSAGE = %q{^\s*[pP]?\s*0*([0-9]+(\.[0-9]+)?)\s*$}

    module_function

    def kind(repository)
      return nil unless repository.is_a?(::Repository)

      name = repository.name.to_s.strip.downcase
      return :line if Vials.lines.include?(name)

      :lot if Vials.lots.include?(name)
    end

    def repository_ids(user, names)
      ::Repository.active.readable_by_user(user).where('LOWER(TRIM(repositories.name)) IN (?)', names).pluck(:id)
    end

    def lot_rows_sql(user)
      ids = repository_ids(user, Vials.lots)
      return 'SELECT NULL::bigint AS id WHERE FALSE' if ids.empty?

      "SELECT id FROM repository_rows WHERE archived = FALSE AND repository_id IN (#{ids.map(&:to_i).join(',')})"
    end

    # lot_id -> line_id for every lot whose chain of lot parents reaches a line of `line_repository_ids`.
    def ancestry_sql(user, line_repository_ids)
      lines = line_repository_ids.map(&:to_i).presence || [0]
      <<~SQL.squish
        WITH RECURSIVE obt_lots AS (#{lot_rows_sql(user)}),
        obt_anc(lot_id, line_id) AS (
          SELECT c.child_id, c.parent_id FROM repository_row_connections c
            JOIN repository_rows l ON l.id = c.parent_id AND l.repository_id IN (#{lines.join(',')})
           WHERE c.child_id IN (SELECT id FROM obt_lots)
          UNION
          SELECT c.child_id, a.line_id FROM repository_row_connections c
            JOIN obt_anc a ON a.lot_id = c.parent_id
           WHERE c.child_id IN (SELECT id FROM obt_lots)
        )
      SQL
    end

    # One row per line of `repository`: line_id, vials (counted), pooled (lots), uncounted (lots not in vials), pmin, pmax.
    def line_totals_sql(repository, user)
      <<~SQL.squish
        #{ancestry_sql(user, [repository.id])},
        obt_shared AS (SELECT lot_id, COUNT(DISTINCT line_id) AS lines FROM obt_anc GROUP BY lot_id),
        obt_stock AS (
          SELECT rc.repository_row_id AS lot_id,
                 CASE WHEN LOWER(TRIM(u.data)) IN ('vial', 'vials') THEN sv.amount END AS vials
            FROM repository_stock_values sv
            JOIN repository_cells rc ON rc.value_id = sv.id AND rc.value_type = 'RepositoryStockValue'
            LEFT JOIN repository_stock_unit_items u ON u.id = sv.repository_stock_unit_item_id
           WHERE rc.repository_row_id IN (SELECT lot_id FROM obt_anc)
        ),
        obt_passage AS (
          SELECT rc.repository_row_id AS lot_id,
                 (regexp_match(COALESCE(tv.data, li.data, nv.data::text, ''), '#{PASSAGE}'))[1]::numeric AS p
            FROM repository_cells rc
            JOIN repository_columns col ON col.id = rc.repository_column_id AND LOWER(TRIM(col.name)) = 'passage'
            LEFT JOIN repository_text_values tv ON rc.value_type = 'RepositoryTextValue' AND tv.id = rc.value_id
            LEFT JOIN repository_list_values lv ON rc.value_type = 'RepositoryListValue' AND lv.id = rc.value_id
            LEFT JOIN repository_list_items li ON li.id = lv.repository_list_item_id
            LEFT JOIN repository_number_values nv ON rc.value_type = 'RepositoryNumberValue' AND nv.id = rc.value_id
           WHERE rc.repository_row_id IN (SELECT lot_id FROM obt_anc)
        )
        SELECT a.line_id,
               COALESCE(SUM(st.vials) FILTER (WHERE sh.lines = 1), 0) AS vials,
               COUNT(DISTINCT a.lot_id) FILTER (WHERE sh.lines > 1) AS pooled,
               COUNT(DISTINCT a.lot_id) FILTER (WHERE sh.lines = 1 AND st.vials IS NULL) AS uncounted,
               MIN(pa.p) AS pmin, MAX(pa.p) AS pmax
          FROM (SELECT DISTINCT lot_id, line_id FROM obt_anc) a
          JOIN obt_shared sh ON sh.lot_id = a.lot_id
          LEFT JOIN obt_stock st ON st.lot_id = a.lot_id
          LEFT JOIN obt_passage pa ON pa.lot_id = a.lot_id
         GROUP BY a.line_id
      SQL
    end

    # One row per lot of `repository` that has a line: lot_id, parent_names ("A; B"), parent_id (only when exactly one line).
    def lot_parents_sql(user)
      line_ids = repository_ids(user, Vials.lines)
      <<~SQL.squish
        #{ancestry_sql(user, line_ids)}
        SELECT a.lot_id,
               STRING_AGG(DISTINCT l.name, '; ') AS parent_names,
               CASE WHEN COUNT(DISTINCT a.line_id) = 1 THEN MIN(a.line_id) END AS parent_id,
               CASE WHEN COUNT(DISTINCT a.line_id) = 1 THEN MIN(l.repository_id) END AS parent_repository_id
          FROM obt_anc a JOIN repository_rows l ON l.id = a.line_id
         GROUP BY a.lot_id
      SQL
    end

    def passage_range(min, max)
      return nil if min.nil?

      fmt = ->(v) { "P#{v.to_d.frac.zero? ? v.to_i : v.to_d.to_s('F')}" }
      min == max ? fmt.(min) : "#{fmt.(min)}-#{fmt.(max)}"
    end

    # --- the inventory rows query (prepended on Lists::RepositoryRowsService) -------------------------------------------------------
    module RowsService
      SORTS = { 'obt_vials' => :line, 'obt_passages' => :line, 'obt_parent_line' => :lot }.freeze

      private

      def obt_kind
        return @obt_kind if defined?(@obt_kind)

        @obt_kind = @is_snapshot ? nil : NestedRows.kind(@repository)
      end

      def obt_sort?
        column = @params.dig(:order, :column).to_s
        SORTS[column] && SORTS[column] == obt_kind
      end

      def add_sort_joins
        return super unless obt_sort?

        @records = if obt_kind == :line
                     @records.joins("LEFT JOIN (#{NestedRows.line_totals_sql(@repository, @user)}) obt_sort ON obt_sort.line_id = repository_rows.id")
                   else
                     @records.joins("LEFT JOIN (#{NestedRows.lot_parents_sql(@user)}) obt_sort ON obt_sort.lot_id = repository_rows.id")
                   end
      end

      def sort_column
        return super unless obt_sort?

        case @params.dig(:order, :column).to_s
        when 'obt_vials' then 'COALESCE(obt_sort.vials, 0)'
        when 'obt_passages' then 'obt_sort.pmin'
        else 'LOWER(obt_sort.parent_names)'
        end
      end

      def add_extra_fields
        super
        case obt_kind
        when :line
          @records = @records.joins("LEFT JOIN (#{NestedRows.line_totals_sql(@repository, @user)}) obt_x ON obt_x.line_id = repository_rows.id")
                             .select('MAX(obt_x.vials) AS obt_vials', 'MAX(obt_x.pooled) AS obt_pooled',
                                     'MAX(obt_x.uncounted) AS obt_uncounted', 'MIN(obt_x.pmin) AS obt_pmin', 'MAX(obt_x.pmax) AS obt_pmax')
        when :lot
          @records = @records.joins("LEFT JOIN (#{NestedRows.lot_parents_sql(@user)}) obt_x ON obt_x.lot_id = repository_rows.id")
                             .select('MAX(obt_x.parent_names) AS obt_parent_names', 'MAX(obt_x.parent_id) AS obt_parent_id',
                                     'MAX(obt_x.parent_repository_id) AS obt_parent_repository_id')
        end
      end
    end

    # --- the row JSON (prepended on Lists::RepositoryRowSerializer) -------------------------------------------------------------------
    module RowSerializer
      def attributes(requested_attrs = nil, reload = false)
        data = super
        if object.has_attribute?(:obt_vials)
          data['obt_vials'] = { vials: StockGuards.quantity(object.obt_vials.to_d, nil), pooled: object.obt_pooled.to_i,
                                uncounted: object.obt_uncounted.to_i, row_id: object.id }
          data['obt_passages'] = NestedRows.passage_range(object.obt_pmin, object.obt_pmax)
        elsif object.has_attribute?(:obt_parent_names)
          parent_id = object.obt_parent_id
          url = if parent_id && object.obt_parent_repository_id
                  Rails.application.routes.url_helpers.repository_path(object.obt_parent_repository_id, landing_page: true, row_id: parent_id)
                end
          data['obt_parent_line'] = { names: object.obt_parent_names, url: url }
        end
        data
      end
    end

    # --- the inventory JSON (prepended on RepositorySerializer): tells the table which computed columns to show ---------------------
    module RepositoryJson
      def attributes(requested_attrs = nil, reload = false)
        data = super
        data[:obt_nested_kind] = NestedRows.kind(object)&.to_s
        data
      end
    end


    # The lots of one line for its expanded detail rows (GET /obt/vials?id=<line>&nested=1): the same lots as the totals (direct + lot
    # descendants, pooled flagged), with Vials' per-lot fields (link, passage, owner, status, vials, slots) plus freeze date and Myco.
    class LineLots < Vials
      private

      def summary
        return nil unless NestedRows.kind(@item.repository) == :line

        pairs = ::ActiveRecord::Base.connection.select_rows(
          "#{NestedRows.ancestry_sql(@user, NestedRows.repository_ids(@user, Vials.lines))} SELECT DISTINCT lot_id, line_id FROM obt_anc"
        )
        mine = pairs.select { |_, line| line.to_i == @item.id }.map { |lot, _| lot.to_i }
        lines_per_lot = pairs.group_by { |lot, _| lot.to_i }.transform_values(&:size)
        lots = read(active_lots.where(id: mine).to_a).map { |lot| lot.merge(pooled: lines_per_lot[lot[:id]].to_i > 1) }
        lots.sort_by! { |lot| [lot[:passage] == Vials::NO_PASSAGE ? 1 : 0, natural(lot[:passage]), natural(lot[:name])] }
        { line: link(@item), lots: lots.map { |lot| lot.merge(vials: lot[:vials] && number(lot[:vials])) } }
      end
    end

    def install
      ::Lists::RepositoryRowsService.prepend(RowsService) unless ::Lists::RepositoryRowsService < RowsService
      ::Lists::RepositoryRowSerializer.prepend(RowSerializer) unless ::Lists::RepositoryRowSerializer < RowSerializer
      ::RepositorySerializer.prepend(RepositoryJson) unless ::RepositorySerializer < RepositoryJson
    end
  end
end
