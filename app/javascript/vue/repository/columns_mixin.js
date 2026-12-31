import axios from '../../packs/custom_axios.js';
import cellRenderer from './renderers/cell_renderer.vue';
import nameRenderer from './renderers/name_renderer.vue';
import assignedRenderer from './renderers/assigned_renderer.vue';
import connectionsRenderer from './renderers/connections_renderer.vue';
import consumeRenderer from './renderers/consume_renderer.vue';
import remindersRenderer from './renderers/reminders_renderer.vue';
import nestedRowsVialsRenderer from './renderers/nested_rows_vials_renderer.vue';
import nestedRowsParentRenderer from './renderers/nested_rows_parent_renderer.vue';
import {
  index_new_repository_repository_columns_path
} from '../../routes.js';

export default {
  components: {
    cellRenderer,
    nameRenderer,
    consumeRenderer,
    assignedRenderer,
    remindersRenderer,
    connectionsRenderer,
    nestedRowsVialsRenderer,
    nestedRowsParentRenderer
  },
  data() {
    return {
      repositoryColumnsDef: []
    };
  },
  computed: {
    defaultRepositoryColumnsDef() {
      let columns = [];
      columns.push({
        field: 'active_reminders_count',
        headerComponentParams: {
          html: '<div class="sn-icon sn-icon-notifications"></div>'
        },
        headerName: this.i18n.t('repositories.table.reminders'),
        sortable: true,
        suppressColumnsToolPanel: true,
        cellRenderer: 'remindersRenderer',
        maxWidth: 80,
        minWidth: 80,
        pinned: 'left'
      });
      columns.push({
        field: 'name',
        headerName: this.i18n.t('repositories.table.row_name'),
        sortable: true,
        suppressColumnsToolPanel: true,
        cellRenderer: 'nameRenderer',
        cellRendererParams: {
          legacyId: -4
        }
      });
      columns.push({
        field: 'code',
        headerName: this.i18n.t('repositories.table.id'),
        sortable: true,
        hide: true, // hidden unless the user shows it (owner 2026-12-29); saved table state wins
        cellRendererParams: {
          legacyId: -3
        }
      });

      if (!this.repositoryVersion.attributes.is_snapshot) {
        columns.push({
          field: 'assigned_tasks_count',
          headerName: this.i18n.t('repositories.table.assigned'),
          sortable: true,
          hide: this.columnHidden,
          cellRenderer: 'assignedRenderer'
        });
      }

      columns.push({
        field: 'connections_count',
        headerName: this.i18n.t('repositories.table.relationships'),
        hide: this.columnHidden,
        cellRenderer: 'connectionsRenderer',
        cellRendererParams: {
          legacyId: -11
        }
      });
      columns.push({
        field: 'created_at',
        headerName: this.i18n.t('repositories.table.added_on'),
        sortable: true,
        hide: this.columnHidden,
        cellRendererParams: {
          legacyId: -6
        },
      });
      columns.push({
        field: 'created_by',
        headerName: this.i18n.t('repositories.table.added_by'),
        sortable: true,
        hide: this.columnHidden,
        cellRendererParams: {
          legacyId: -5
        },
      });
      columns.push({
        field: 'updated_at',
        headerName: this.i18n.t('repositories.table.updated_on'),
        sortable: true,
        hide: this.columnHidden,
        cellRendererParams: {
          legacyId: -7
        },
      });
      columns.push({
        field: 'last_modified_by',
        headerName: this.i18n.t('repositories.table.updated_by'),
        sortable: true,
        hide: this.columnHidden,
        cellRendererParams: {
          legacyId: -8
        },
      });
      if (this.currentViewMode === 'archived') {
        columns.push({
          field: 'archived_on',
          headerName: this.i18n.t('repositories.table.archived_on'),
          sortable: true,
          hide: this.columnHidden,
          cellRendererParams: {
            legacyId: -9
          },
        });
        columns.push({
          field: 'archived_by',
          headerName: this.i18n.t('repositories.table.archived_by'),
          sortable: true,
          hide: this.columnHidden,
          cellRendererParams: {
            legacyId: -10
          },
        });
      }
      return columns;
    },
    minWidth() {
      return {
        'RepositoryDateTimeValue': 220,
        'RepositoryTimeValue': 160,
        'RepositoryDateValue': 180,
        'RepositoryDateTimeRangeValue': 350,
        'RepositoryTimeRangeValue': 200,
        'RepositoryDateRangeValue': 250
      }
    }
  },
  mounted() {
    if (this.repositoryVersion) {
      this.loadRepositoryColumns();
    }
  },
  methods: {
    // Inventory headers: full names wrap (no cut-off), hover text and an "i" button with the column's description (owner 2026-12-29).
    // Built-in columns describe themselves via i18n; custom columns use their stored description. Widths stay with the table.
    withInventoryHeader(column, description) {
      const params = column.headerComponentParams || {};
      const min = params.html ? null : this.headerWordMinWidth(column.headerName, !!description);
      return {
        ...column,
        ...(min && min > (column.minWidth || 0) ? { minWidth: min } : {}),
        wrapHeaderText: true,
        autoHeaderHeight: true,
        headerComponentParams: {
          ...params,
          wrapHeader: !params.html,
          description: description || '',
          infoButtonLabel: this.i18n.t('repositories.table.column_description_button')
        }
      };
    },
    // A column is never narrower than its longest header WORD (names break only at spaces and after underscores), so no word is cut:
    // the owner allowed "expanding a column based on its header name". Widths themselves stay with the table (fit, saved state).
    headerWordMinWidth(name, withInfo) {
      if (!name) return null;
      if (!this.headerMeasureCtx) {
        this.headerMeasureCtx = document.createElement('canvas').getContext('2d');
        const family = getComputedStyle(document.body).fontFamily || 'sans-serif';
        this.headerMeasureCtx.font = `700 13px ${family}`;
      }
      const words = String(name).split(/\s+|(?<=_)/).filter(Boolean);
      const widest = Math.max(...words.map((w) => this.headerMeasureCtx.measureText(w).width));
      // cell padding (2 x 17), sort icon slot (24 + gap 8), info icon (18), safety margin
      return Math.ceil(widest + 34 + 32 + (withInfo ? 18 : 0) + 8);
    },
    // Nested rows (add-on nested_rows.rb): computed, read-only columns. Cell_Lines: Vials (with the arrow that shows the lots) and
    // Passages; Cell_Lots: Parent line. No columnId: Manage columns does not offer them (not real inventory columns).
    nestedRowsColumns() {
      const kind = this.repositoryVersion?.attributes?.obt_nested_kind;
      const t = (key) => this.i18n.t(`obt_nested_rows.${key}`);
      if (kind === 'line') {
        return [
          this.withInventoryHeader({
            field: 'obt_vials',
            headerName: t('vials'),
            sortable: true,
            minWidth: 230,
            cellRenderer: 'nestedRowsVialsRenderer',
            suppressColumnsToolPanel: true
          }, t('vials_description')),
          this.withInventoryHeader({
            field: 'obt_passages',
            headerName: t('passages'),
            sortable: true,
            minWidth: 120,
            valueGetter: (params) => params.data?.obt_passages || '',
            suppressColumnsToolPanel: true
          }, t('passages_description'))
        ];
      }
      if (kind === 'lot') {
        return [this.withInventoryHeader({
          field: 'obt_parent_line',
          headerName: t('parent_line'),
          sortable: true,
          minWidth: 150,
          cellRenderer: 'nestedRowsParentRenderer',
          suppressColumnsToolPanel: true
        }, t('parent_line_description'))];
      }
      return [];
    },
    builtInDescription(field) {
      return this.i18n.t(`repositories.table.descriptions.${field}`, { defaultValue: '' });
    },
    legacyColumnIds() {
      const headerIDs = [];
      const activeConfig = this.$refs.repositoryTable.gridApi?.getColumnState();

      if (activeConfig) {
        const pinnedSorted = activeConfig.filter(column => column.pinned === 'left').concat(activeConfig.filter(column => column.pinned !== 'left'));
        pinnedSorted.forEach((column) => {
          const legacyId = this.repositoryColumnsDef.find((col) => col.field == column.colId)?.cellRendererParams?.legacyId;
          if (legacyId) {
            headerIDs.push(legacyId);
          }
        });
      }

      return headerIDs;
    },
    loadRepositoryColumns() {
      axios.get(index_new_repository_repository_columns_path(this.repositoryVersion.id))
        .then((response) => {
          let columns = this.defaultRepositoryColumnsDef.map((col) => this.withInventoryHeader(col, this.builtInDescription(col.field)));
          response.data.data.forEach((column) => {
            let field = `col_${column.id}`;
            if (column.attributes.data_type == 'RepositoryStockValue') {
              field = 'stock';
            }
            const metadata = column.attributes.metadata || {};
            const wrapValues = metadata.wrap === true || metadata.wrap === 'true';
            // the column's own minimum width (Manage columns / layout file): fitting and narrower saved widths never go below it
            const ownMin = Number.isInteger(Number(metadata.width)) && Number(metadata.width) >= 60 ? Number(metadata.width) : 0;
            columns.push(this.withInventoryHeader({
              field: field,
              headerName: column.attributes.name,
              wrapText: wrapValues,
              autoHeight: wrapValues,
              sortable: true,
              cellRenderer: 'cellRenderer',
              hide: !(field == 'stock') && this.columnHidden,
              minWidth: Math.max(this.minWidth[column.attributes.data_type] || 150, ownMin),
              cellRendererParams: {
                repositoryId: this.repositoryVersion.id,
                columnId: column.id,
                columnDataType: column.attributes.data_type,
                legacyId: parseInt(column.id, 10),
                columnItems: column.attributes.column_items,
                metadata: column.attributes.metadata,
                addOptionPath: column.attributes.add_option_path || null
              },
              suppressColumnsToolPanel: true
            }, metadata.description));

            if (field == 'stock' && this.myModuleId && !this.repositoryVersion.attributes.is_snapshot) {
              columns.push(this.withInventoryHeader({
                field: 'consumed_stock',
                headerName: this.i18n.t('repositories.table.row_consumption'),
                sortable: true,
                suppressColumnsToolPanel: true,
                cellRenderer: 'consumeRenderer',
                cellRendererParams: {
                  repositoryId: this.repositoryVersion.id,
                }
              }, this.builtInDescription('consumed_stock')));
            }
          });
          this.repositoryColumnsDef = columns.concat(this.nestedRowsColumns());
        })
        .catch(() => {
          // TODO: Improve this, this is catching errors silently and is difficult to debug.

          // For private repositories we can't load the columns
          this.repositoryColumnsDef = this.defaultRepositoryColumnsDef.map((col) => this.withInventoryHeader(col, this.builtInDescription(col.field)));
        });
    }
  }
};
