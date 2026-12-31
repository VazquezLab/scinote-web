<template>
  <!-- Editor for a list or checklist value (fork): nested menu when the column has a tree or an ontology binding, type-ahead when it is
       an open list, else the usual dropdown. `multiple` = checklist (array of ids). -->
  <ListTreeSelect v-if="mode === 'tree'" :items="items" :tree="metadata.tree || []" :value="value" :multiple="multiple"
                  :ontology="scope" :columnId="columnId" :addOptionUrl="addOptionUrl" :clearable="clearable"
                  :borderless="borderless" :wrapLabel="wrapLabel" :placeholder="placeholder" :size="size"
                  @change="$emit('change', $event)" @optionAdded="$emit('optionAdded', $event)" />
  <ListOpenCombobox v-else-if="mode === 'open'" :items="items" :value="value" :addOptionUrl="addOptionUrl" :clearable="clearable"
                    :borderless="borderless" :wrapLabel="wrapLabel" :placeholder="placeholder" :size="size"
                    @change="$emit('change', $event)" @optionAdded="$emit('optionAdded', $event)" />
  <SelectDropdown v-else class="flex w-full" :class="wrapLabel ? 'min-h-10' : 'h-10'" :wrapLabel="wrapLabel" :searchable="true"
                  :options="flatOptions" :borderless="borderless" :clearable="clearable" :size="size" :value="value"
                  :multiple="multiple" :withCheckboxes="multiple"
                  :placeholder="placeholder" :no-options-placeholder="placeholder" @change="$emit('change', $event)" />
</template>

<script>
import SelectDropdown from '../shared/select_dropdown.vue';
import ListTreeSelect from './list_tree_select.vue';
import ListOpenCombobox from './list_open_combobox.vue';
import { ontologyScope } from './list_menu_utils.js';

export default {
  name: 'ListValueEditor',
  components: { SelectDropdown, ListTreeSelect, ListOpenCombobox },
  props: {
    items: { type: Array, default: () => [] }, // [[id, label, curie?]] (raw labels)
    metadata: { type: Object, default: () => ({}) },
    value: { type: [Number, String, Array], default: null },
    multiple: { type: Boolean, default: false },
    columnId: { type: [Number, String], default: null },
    addOptionUrl: { type: String, default: null },
    clearable: { type: Boolean, default: true },
    borderless: { type: Boolean, default: false },
    wrapLabel: { type: Boolean, default: false },
    placeholder: { type: String, default: null },
    size: { type: String, default: 'sm' }
  },
  emits: ['change', 'optionAdded'],
  computed: {
    scope() { return ontologyScope(this.metadata); },
    mode() {
      if ((Array.isArray(this.metadata?.tree) && this.metadata.tree.length > 0) || this.scope) return 'tree';
      if (!this.multiple && (this.metadata?.open === true || this.metadata?.open === 'true')) return 'open';
      return 'flat';
    },
    flatOptions() { return this.items.map((item) => [item[0], item[1]]); }
  }
};
</script>
