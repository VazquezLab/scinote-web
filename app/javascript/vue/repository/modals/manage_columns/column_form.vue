<template>
  <div>
    <div class="modal-header">
      <button type="button" class="close" data-dismiss="modal" aria-label="Close" data-e2e="e2e-BT-manageColumnsModal-close">
        <i class="sn-icon sn-icon-close"></i>
      </button>
      <h4 class="modal-title truncate !flex items-center gap-2">
        <span v-if="column">{{ i18n.t('libraries.manange_modal_column.edit.title', { name: column.headerName }) }}</span>
        <span v-else>{{ i18n.t('libraries.manange_modal_column.new.title') }}</span>
      </h4>
    </div>
    <div class="modal-body">
      <NameTypeFields
        v-model:name="name"
        v-model:dataType="dataType"
        :nameError="nameError"
        :disabledType="!!column"
        :options="typeOptions"
      />
      <hr v-if="typeComponent" />
      <component
        :is="typeComponent"
        v-if="typeComponent"
        ref="typeFields"
        :column="column"
        :repositoryId="repositoryId"
        :kind="typeKind"
      />
      <hr />
      <div class="sci-input-container-v2 !h-auto mb-4">
        <label class="sci-label" for="obt-column-description">{{ i18n.t('libraries.manange_modal_column.description_label') }}</label>
        <textarea id="obt-column-description" v-model="description" rows="3" :maxlength="descriptionMax"
                  class="sci-input-field !h-auto py-2" data-e2e="e2e-IF-manageColumns-description"
                  :placeholder="i18n.t('libraries.manange_modal_column.description_placeholder')"></textarea>
        <div v-if="descriptionError" class="text-sn-delete-red text-xs mt-1">{{ descriptionError }}</div>
      </div>
      <div class="flex items-center gap-2">
        <div class="sci-checkbox-container">
          <input type="checkbox" id="obt-column-wrap" v-model="wrap" class="sci-checkbox" data-e2e="e2e-CB-manageColumns-wrap" />
          <span class="sci-checkbox-label"></span>
        </div>
        <label class="sci-label !mb-0" for="obt-column-wrap">{{ i18n.t('libraries.manange_modal_column.wrap_label') }}</label>
      </div>
      <div class="sci-input-container-v2 mt-4 w-56">
        <label class="sci-label" for="obt-column-width">{{ i18n.t('libraries.manange_modal_column.width_label') }}</label>
        <input id="obt-column-width" v-model="width" type="number" min="60" max="1200" step="10" class="sci-input-field"
               data-e2e="e2e-IF-manageColumns-width" :placeholder="i18n.t('libraries.manange_modal_column.width_placeholder')" />
        <div v-if="widthError" class="text-sn-delete-red text-xs mt-1">{{ widthError }}</div>
      </div>
    </div>
    <div class="modal-footer">
      <button class="btn btn-secondary" @click="$emit('back')">
        {{ i18n.t('general.cancel') }}
      </button>
      <button class="btn btn-success" :disabled="saving" @click="save" data-e2e="e2e-BT-invItems-manageColumns-save">
        {{ column ? i18n.t('libraries.manange_modal_column.edit.button') : i18n.t('libraries.manange_modal_column.new.button') }}
      </button>
    </div>
  </div>
</template>

<script>
/* global HelperModule GLOBAL_CONSTANTS */
import axios from '../../../../packs/custom_axios.js';
import {
  repository_repository_columns_text_columns_path,
  repository_repository_columns_text_column_path,
  repository_repository_columns_number_columns_path,
  repository_repository_columns_number_column_path,
  repository_repository_columns_asset_columns_path,
  repository_repository_columns_asset_column_path,
  repository_repository_columns_list_columns_path,
  repository_repository_columns_list_column_path,
  repository_repository_columns_checklist_columns_path,
  repository_repository_columns_checklist_column_path,
  repository_repository_columns_status_columns_path,
  repository_repository_columns_status_column_path,
  repository_repository_columns_stock_columns_path,
  repository_repository_columns_stock_column_path,
  repository_repository_columns_date_time_columns_path,
  repository_repository_columns_date_time_column_path
} from '../../../../routes.js';
import NameTypeFields from './name_type_fields.vue';
import NumberColumnType from './column_types/number.vue';
import ListColumnType from './column_types/list.vue';
import ChecklistColumnType from './column_types/checklist.vue';
import StatusColumnType from './column_types/status.vue';
import StockColumnType from './column_types/stock.vue';
import DateTimeColumnType from './column_types/date_time.vue';
import { CREATABLE_TYPES, typeLabel } from './column_types.js';

const ROUTES = {
  RepositoryTextValue: { create: repository_repository_columns_text_columns_path, update: repository_repository_columns_text_column_path },
  RepositoryNumberValue: { create: repository_repository_columns_number_columns_path, update: repository_repository_columns_number_column_path },
  RepositoryAssetValue: { create: repository_repository_columns_asset_columns_path, update: repository_repository_columns_asset_column_path },
  RepositoryListValue: { create: repository_repository_columns_list_columns_path, update: repository_repository_columns_list_column_path },
  RepositoryChecklistValue: { create: repository_repository_columns_checklist_columns_path, update: repository_repository_columns_checklist_column_path },
  RepositoryStatusValue: { create: repository_repository_columns_status_columns_path, update: repository_repository_columns_status_column_path },
  RepositoryStockValue: { create: repository_repository_columns_stock_columns_path, update: repository_repository_columns_stock_column_path },
  RepositoryDateValue: { create: repository_repository_columns_date_time_columns_path, update: repository_repository_columns_date_time_column_path },
  RepositoryTimeValue: { create: repository_repository_columns_date_time_columns_path, update: repository_repository_columns_date_time_column_path },
  RepositoryDateTimeValue: { create: repository_repository_columns_date_time_columns_path, update: repository_repository_columns_date_time_column_path }
};

const TYPE_COMPONENTS = {
  RepositoryNumberValue: NumberColumnType,
  RepositoryListValue: ListColumnType,
  RepositoryChecklistValue: ChecklistColumnType,
  RepositoryStatusValue: StatusColumnType,
  RepositoryStockValue: StockColumnType,
  RepositoryDateValue: DateTimeColumnType,
  RepositoryTimeValue: DateTimeColumnType,
  RepositoryDateTimeValue: DateTimeColumnType
};

const TYPE_KINDS = {
  RepositoryDateValue: 'date',
  RepositoryTimeValue: 'time',
  RepositoryDateTimeValue: 'datetime'
};

export default {
  name: 'ColumnForm',
  components: { NameTypeFields },
  props: {
    column: { type: Object, default: null },
    repositoryId: { type: [String, Number], required: true },
    columnDefs: { type: Array, required: true }
  },
  data() {
    return {
      name: this.column?.headerName || '',
      dataType: this.column ? this.column.cellRendererParams.columnDataType.replace('RangeValue', 'Value') : 'RepositoryTextValue',
      nameError: null,
      description: this.column?.cellRendererParams?.metadata?.description || '',
      wrap: !!this.column?.cellRendererParams?.metadata?.wrap,
      descriptionError: null,
      width: this.column?.cellRendererParams?.metadata?.width ?? '',
      widthError: null,
      descriptionMax: 500,
      saving: false
    };
  },
  computed: {
    typeComponent() {
      return TYPE_COMPONENTS[this.dataType] || null;
    },
    typeKind() {
      return TYPE_KINDS[this.dataType];
    },
    hasStockColumn() {
      return this.columnDefs.some((col) => col.field === 'stock');
    },
    stockDisabled() {
      if (this.dataType === 'RepositoryStockValue') return false;

      return !GLOBAL_CONSTANTS.STOCK_MANAGEMENT_ENABLED || this.hasStockColumn;
    },
    typeOptions() {
      return CREATABLE_TYPES.map((type) => {
        const meta = {};
        if (type === 'RepositoryStockValue' && this.stockDisabled) {
          meta.disabled = true;
          if (this.hasStockColumn) {
            meta.tooltip = this.i18n.t('libraries.manange_modal_column.stock_type.one_per_inventory');
          }
        }
        return [type, typeLabel(this.i18n, type), meta];
      });
    }
  },
  methods: {
    save() {
      this.nameError = null;
      this.descriptionError = null;
      this.widthError = null;
      const width = String(this.width ?? '').trim();
      if (width !== '' && !(/^\d+$/.test(width) && Number(width) >= 60 && Number(width) <= 1200)) {
        this.widthError = this.i18n.t('libraries.manange_modal_column.width_invalid');
        return;
      }

      if (this.description.length > this.descriptionMax) {
        this.descriptionError = this.i18n.t('libraries.manange_modal_column.description_too_long', { count: this.descriptionMax });
        return;
      }

      if (!this.name.trim()) {
        this.nameError = this.i18n.t('libraries.manange_modal_column.empty_name_error');
        return;
      }

      if (this.$refs.typeFields && !this.$refs.typeFields.valid()) return;

      this.saving = true;
      const extra = this.$refs.typeFields?.payload() || {};
      let columnType = this.dataType;
      if (Object.prototype.hasOwnProperty.call(extra, 'range')) {
        if (extra.range) columnType = this.dataType.replace('Value', 'RangeValue');
        delete extra.range;
      }

      // description and wrap are top-level (outside the type-specific metadata), merged into the column's metadata by the server
      const body = { repository_column: { name: this.name, ...extra, description: this.description.trim(), wrap: this.wrap, width: String(this.width ?? '').trim() } };
      const routes = ROUTES[this.dataType];

      let request;
      if (this.column) {
        request = axios.patch(routes.update(this.repositoryId, this.column.cellRendererParams.columnId), body);
      } else {
        body.repository_column.column_type = columnType;
        request = axios.post(routes.create(this.repositoryId), body);
      }

      request.then((response) => {
        this.saving = false;
        this.$emit('saved', response.data.message);
      }).catch((error) => {
        this.saving = false;
        const errors = error.response?.data || {};
        const columnErrors = errors.repository_column || errors;
        if (columnErrors.width) {
          this.widthError = Array.isArray(columnErrors.width) ? columnErrors.width[0] : columnErrors.width;
          return;
        }
        if (columnErrors.description) {
          this.descriptionError = Array.isArray(columnErrors.description) ? columnErrors.description[0] : columnErrors.description;
          return;
        }
        if (columnErrors.name) {
          this.nameError = Array.isArray(columnErrors.name) ? columnErrors.name[0] : columnErrors.name;
          return;
        }
        const firstKey = Object.keys(columnErrors)[0];
        const firstValue = firstKey ? columnErrors[firstKey] : null;
        const message = Array.isArray(firstValue) ? firstValue[0] : firstValue;
        HelperModule.flashAlertMsg(message || this.i18n.t('general.error'), 'danger');
      });
    }
  }
};
</script>
