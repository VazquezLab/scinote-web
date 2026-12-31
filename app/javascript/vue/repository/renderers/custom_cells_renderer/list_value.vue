<template>
  <CurieHover :terms="hoverTerms">
    <div v-if="canManage" class="relative">
      <ListValueEditor
        :items="items"
        :metadata="params.metadata || {}"
        :value="listValue"
        :columnId="params.colDef.cellRendererParams.columnId"
        :addOptionUrl="addOptionUrl"
        :borderless="true"
        :clearable="true"
        :wrapLabel="wrapValues"
        size="sm"
        @change="changeValue"
        @optionAdded="optionAdded"
      />
    </div>
    <div v-else :class="wrapValues ? 'whitespace-normal break-words !leading-normal' : ''">
      {{ selectedOption ? selectedOption[1] : '' }}
    </div>
  </CurieHover>
</template>

<script>
import ListValueEditor from '../../list_value_editor.vue';
import CurieHover from '../../curie_hover.vue';
import { normalizeItems, ontologyScope } from '../../list_menu_utils.js';

// fork: an option added in one cell (or in the item card) of an open list is offered in every other cell of that column at once
export const LIST_OPTION_ADDED = 'obt:list-option-added';

export default {
  name: 'ListValue',
  props: {
    params: {
      required: true
    }
  },
  components: {
    ListValueEditor,
    CurieHover
  },
  data: () => ({
    listValue: null,
    items: []
  }),
  computed: {
    // column setting "Wrap long values" (repository_columns.metadata.wrap)
    wrapValues() {
      const wrap = this.params.metadata?.wrap;
      return wrap === true || wrap === 'true';
    },
    selectedOption() {
      return this.items.find((option) => option[0] === Number(this.listValue));
    },
    // ontology-bound column: hovering the value shows its UBERON / CL ID (or "lab term")
    hoverTerms() {
      if (!ontologyScope(this.params.metadata) || !this.selectedOption) return [];
      return [{ label: this.selectedOption[1], curie: this.selectedOption[2] }];
    },
    canManage() {
      return this.params?.data?.permissions?.manage || false;
    },
    // open lists and ontology-bound columns let item editors add options
    addOptionUrl() {
      const { repositoryId, columnId, addOptionPath } = this.params.colDef.cellRendererParams;
      const open = this.params.metadata?.open;
      if (!(open === true || open === 'true') && !ontologyScope(this.params.metadata)) return null;
      return addOptionPath || `/repositories/${repositoryId}/repository_columns/list_columns/${columnId}/options`;
    }
  },
  created() {
    this.listValue = this.params?.value?.value?.id;
    this.items = normalizeItems(this.params.colDef.cellRendererParams.columnItems);
    window.addEventListener(LIST_OPTION_ADDED, this.onOptionAdded);
  },
  beforeUnmount() {
    window.removeEventListener(LIST_OPTION_ADDED, this.onOptionAdded);
  },
  methods: {
    changeValue(newValue) {
      this.listValue = newValue;

      this.params.dtComponent.$emit(
        'updateCell',
        this.params.data,
        this.params.colDef,
        newValue
      );
    },
    optionAdded(option) {
      // the column's shared item list (rows rendered later) and every cell already on screen
      const shared = this.params.colDef.cellRendererParams.columnItems;
      if (!shared.some((item) => Number(item.id) === option[0])) shared.push({ id: option[0], label: option[1], curie: option[2] || null });
      window.dispatchEvent(new CustomEvent(LIST_OPTION_ADDED, { detail: { columnId: String(this.params.colDef.cellRendererParams.columnId), option } }));
    },
    onOptionAdded(e) {
      if (e.detail.columnId !== String(this.params.colDef.cellRendererParams.columnId)) return;
      if (!this.items.some((item) => item[0] === e.detail.option[0])) this.items = this.items.concat([e.detail.option]);
      const shared = this.params.colDef.cellRendererParams.columnItems;
      if (!shared.some((item) => Number(item.id) === e.detail.option[0])) shared.push({ id: e.detail.option[0], label: e.detail.option[1], curie: e.detail.option[2] || null });
    }
  }
};
</script>
