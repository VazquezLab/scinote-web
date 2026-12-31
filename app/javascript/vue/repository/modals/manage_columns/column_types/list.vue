<template>
  <div class="flex flex-col gap-4">
    <div>
      <label class="sci-label">{{ i18n.t('libraries.manange_modal_column.list_type.delimiter_label') }}</label>
      <div class="mt-2">
        <SelectDropdown
          :value="delimiterKey"
          :options="delimiterOptions"
          :optionRenderer="DelimiterOption"
          :labelRenderer="DelimiterOption"
          :disabled="!!column"
          @change="delimiterKey = $event"
        />
      </div>
    </div>
    <ItemsEditor
      ref="itemsEditor"
      v-model="items"
      :limit="limit"
      :label="i18n.t('libraries.manange_modal_column.list_type.dropdown_items_label')"
      :placeholder="placeholder"
      :delimiter="delimiterChar"
      :splitPattern="splitPattern"
      :isEditing="!!column"
      :changeWarning="i18n.t('libraries.manange_modal_column.change_multi_select_items_warning')"
    />
    <!-- fork: nested menu / open list are set in the lab layout file (read-only here) -->
    <p v-if="hasTree" class="text-sn-grey text-sm" data-obt-list-hint="tree">{{ i18n.t('repositories.list_options.grouped_hint') }}</p>
    <p v-if="isOpen" class="text-sn-grey text-sm" data-obt-list-hint="open">{{ i18n.t('repositories.list_options.open_hint') }}</p>
  </div>
</template>

<script>
/* global GLOBAL_CONSTANTS */
import ItemsEditor from './items_editor.vue';
import { itemsWithIds } from './item_ids.js';
import SelectDropdown from '../../../../shared/select_dropdown.vue';
import DelimiterOption from './delimiter_option.vue';
import { DELIMITER_CHARS, delimiterOptions } from './delimiter_options.js';

const AUTO_SPLIT_PATTERN = /[\n,;]+/;

export default {
  name: 'ListColumnType',
  components: { ItemsEditor, SelectDropdown },
  props: {
    column: { type: Object, default: null }
  },
  data() {
    return {
      limit: GLOBAL_CONSTANTS.REPOSITORY_LIST_ITEMS_PER_COLUMN,
      delimiterKey: this.column ? (this.column.cellRendererParams?.metadata?.delimiter || 'return') : 'auto',
      items: (this.column?.cellRendererParams?.columnItems || []).map((i) => i.label),
      // fork: the options as loaded, so an edited line keeps its option id (renames keep their ontology ID)
      originalItems: (this.column?.cellRendererParams?.columnItems || []).map((i) => ({ id: i.id, label: i.label }))
    };
  },
  computed: {
    hasTree() {
      const tree = this.column?.cellRendererParams?.metadata?.tree;
      return Array.isArray(tree) && tree.length > 0;
    },
    isOpen() {
      const open = this.column?.cellRendererParams?.metadata?.open;
      return open === true || open === 'true';
    },
    DelimiterOption: () => DelimiterOption,
    delimiterOptions() {
      return delimiterOptions(this.i18n);
    },
    delimiterChar() {
      return DELIMITER_CHARS[this.delimiterKey];
    },
    splitPattern() {
      return this.delimiterKey === 'auto' ? AUTO_SPLIT_PATTERN : null;
    },
    placeholder() {
      return this.i18n.t(`libraries.manange_modal_column.list_type.items_placeholders.${this.delimiterKey}`);
    }
  },
  methods: {
    valid() {
      return this.$refs.itemsEditor.valid();
    },
    payload() {
      const payload = { repository_list_items_attributes: this.column ? itemsWithIds(this.originalItems, this.items) : this.items.map((data) => ({ data })) };
      if (!this.column) payload.metadata = { delimiter: this.delimiterKey };
      return payload;
    }
  }
};
</script>
