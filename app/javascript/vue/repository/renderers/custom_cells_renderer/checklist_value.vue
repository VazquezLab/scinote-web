<template>
  <CurieHover :terms="hoverTerms">
    <div v-if="canManage" class="relative flex items-center gap-2">
      <!-- fork: grouped / ontology menu with checkboxes when the column has a tree or an ontology binding -->
      <ListValueEditor
        v-if="nested"
        class="w-full"
        :items="items"
        :metadata="params.metadata || {}"
        :value="checkListValue"
        :multiple="true"
        :columnId="params.colDef.cellRendererParams.columnId"
        :addOptionUrl="addOptionUrl"
        :borderless="true"
        :clearable="true"
        :wrapLabel="wrapValues"
        size="sm"
        @change="changeValue"
        @optionAdded="optionAdded"
      />
      <SelectDropdown
        v-else
        class="h-10 flex w-full"
        :searchable="true"
        :options="options"
        :borderless="true"
        :multiple="true"
        :withCheckboxes="true"
        :clearable="true"
        size="sm"
        :value="checkListValue"
        @change="changeValue"
      />
    </div>
    <div v-else>
      <template v-if="selectedOptions.length == 0">
        <span>—</span>
      </template>
      <template v-else-if="selectedOptions.length == 1">
        <span>{{ selectedOptions[0][1] }}</span>
      </template>
      <GeneralDropdown v-else>
        <template v-slot:field>
          <span class="text-sn-blue hover:underline cursor-pointer">
            {{ selectedOptions.length }}
            {{ i18n.t('libraries.manange_modal_column.checklist_type.multiple_options') }}
          </span>
        </template>
        <template v-slot:flyout>
          <div v-for="option in selectedOptions" :key="option[0]" class="px-2 py-1">
            {{ option[1] }}
          </div>
        </template>
      </GeneralDropdown>
    </div>
  </CurieHover>
</template>

<script>
import GeneralDropdown from '../../../shared/general_dropdown.vue';
import SelectDropdown from '../../../shared/select_dropdown.vue';
import ListValueEditor from '../../list_value_editor.vue';
import CurieHover from '../../curie_hover.vue';
import { normalizeItems, ontologyScope } from '../../list_menu_utils.js';
import { LIST_OPTION_ADDED } from './list_value.vue';

export default {
  name: 'ChecklistValue',
  props: {
    params: {
      required: true
    }
  },
  components: {
    GeneralDropdown,
    SelectDropdown,
    ListValueEditor,
    CurieHover
  },
  data: () => ({
    checkListValue: [],
    items: []
  }),
  computed: {
    options() {
      return this.items.map((item) => [item[0], item[1]]);
    },
    selectedOptions() {
      return this.items.filter((option) => this.checkListValue.includes(option[0]));
    },
    canManage() {
      return this.params?.data?.permissions?.manage || false;
    },
    wrapValues() {
      const wrap = this.params.metadata?.wrap;
      return wrap === true || wrap === 'true';
    },
    nested() {
      const md = this.params.metadata || {};
      return (Array.isArray(md.tree) && md.tree.length > 0) || !!ontologyScope(md);
    },
    hoverTerms() {
      if (!ontologyScope(this.params.metadata)) return [];
      return this.selectedOptions.map((o) => ({ label: o[1], curie: o[2] }));
    },
    addOptionUrl() {
      const { repositoryId, columnId, addOptionPath } = this.params.colDef.cellRendererParams;
      const open = this.params.metadata?.open;
      if (!(open === true || open === 'true') && !ontologyScope(this.params.metadata)) return null;
      return addOptionPath || `/repositories/${repositoryId}/repository_columns/checklist_columns/${columnId}/options`;
    }
  },
  created() {
    this.items = normalizeItems(this.params.colDef.cellRendererParams.columnItems);
    // option ids as integers on every side (fork, plan ontology-menus v4)
    this.checkListValue = (this.params?.value?.value || []).map((item) => Number(item.value)).filter(Number.isFinite);
    window.addEventListener(LIST_OPTION_ADDED, this.onOptionAdded);
  },
  beforeUnmount() {
    window.removeEventListener(LIST_OPTION_ADDED, this.onOptionAdded);
  },
  methods: {
    changeValue(newValue) {
      this.checkListValue = (newValue || []).map(Number).filter(Number.isFinite);

      this.params.dtComponent.$emit(
        'updateCell',
        this.params.data,
        this.params.colDef,
        this.checkListValue
      );
    },
    optionAdded(option) {
      const shared = this.params.colDef.cellRendererParams.columnItems;
      if (!shared.some((item) => Number(item.id) === option[0])) shared.push({ id: option[0], label: option[1], curie: option[2] || null });
      if (!this.items.some((item) => item[0] === option[0])) this.items = this.items.concat([option]);
      window.dispatchEvent(new CustomEvent(LIST_OPTION_ADDED, { detail: { columnId: String(this.params.colDef.cellRendererParams.columnId), option } }));
    },
    onOptionAdded(e) {
      if (e.detail.columnId !== String(this.params.colDef.cellRendererParams.columnId)) return;
      if (!this.items.some((item) => item[0] === e.detail.option[0])) this.items = this.items.concat([e.detail.option]);
    }
  }
};
</script>
