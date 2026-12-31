<template>
  <div>
    <div v-if="canManage" class="relative">
      <ListValueEditor
        :items="items"
        :metadata="params.metadata || {}"
        :value="listValue"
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
  </div>
</template>

<script>
import ListValueEditor from '../../list_value_editor.vue';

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
    ListValueEditor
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
      return this.items.find((option) => option[0] === this.listValue);
    },
    canManage() {
      return this.params?.data?.permissions?.manage || false;
    },
    addOptionUrl() {
      const { repositoryId, columnId } = this.params.colDef.cellRendererParams;
      const open = this.params.metadata?.open;
      if (!(open === true || open === 'true')) return null;
      return `/repositories/${repositoryId}/repository_columns/list_columns/${columnId}/options`;
    }
  },
  created() {
    this.listValue = this.params?.value?.value?.id;
    this.items = this.params.colDef.cellRendererParams.columnItems.map((item) => [item.id, item.label]);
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
      if (!shared.some((item) => item.id === option[0])) shared.push({ id: option[0], label: option[1] });
      window.dispatchEvent(new CustomEvent(LIST_OPTION_ADDED, { detail: { columnId: String(this.params.colDef.cellRendererParams.columnId), option } }));
    },
    onOptionAdded(e) {
      if (e.detail.columnId !== String(this.params.colDef.cellRendererParams.columnId)) return;
      if (!this.items.some((item) => item[0] === e.detail.option[0])) this.items = this.items.concat([e.detail.option]);
      const shared = this.params.colDef.cellRendererParams.columnItems;
      if (!shared.some((item) => item.id === e.detail.option[0])) shared.push({ id: e.detail.option[0], label: e.detail.option[1] });
    }
  }
};
</script>
