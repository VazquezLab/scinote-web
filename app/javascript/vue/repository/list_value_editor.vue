<template>
  <!-- Editor for a list value (fork): nested menu when the column has a tree, type-ahead when it is an open list, else the usual dropdown. -->
  <ListTreeSelect v-if="mode === 'tree'" :items="items" :tree="metadata.tree" :value="value" :clearable="clearable"
                  :borderless="borderless" :wrapLabel="wrapLabel" :placeholder="placeholder" :size="size"
                  @change="$emit('change', $event)" />
  <ListOpenCombobox v-else-if="mode === 'open'" :items="items" :value="value" :addOptionUrl="addOptionUrl" :clearable="clearable"
                    :borderless="borderless" :wrapLabel="wrapLabel" :placeholder="placeholder" :size="size"
                    @change="$emit('change', $event)" @optionAdded="$emit('optionAdded', $event)" />
  <SelectDropdown v-else class="flex w-full" :class="wrapLabel ? 'min-h-10' : 'h-10'" :wrapLabel="wrapLabel" :searchable="true"
                  :options="items" :borderless="borderless" :clearable="clearable" :size="size" :value="value"
                  :placeholder="placeholder" :no-options-placeholder="placeholder" @change="$emit('change', $event)" />
</template>

<script>
import SelectDropdown from '../shared/select_dropdown.vue';
import ListTreeSelect from './list_tree_select.vue';
import ListOpenCombobox from './list_open_combobox.vue';

export default {
  name: 'ListValueEditor',
  components: { SelectDropdown, ListTreeSelect, ListOpenCombobox },
  props: {
    items: { type: Array, default: () => [] }, // [[id, label]] (raw labels)
    metadata: { type: Object, default: () => ({}) },
    value: { type: [Number, String], default: null },
    addOptionUrl: { type: String, default: null },
    clearable: { type: Boolean, default: true },
    borderless: { type: Boolean, default: false },
    wrapLabel: { type: Boolean, default: false },
    placeholder: { type: String, default: null },
    size: { type: String, default: 'sm' }
  },
  emits: ['change', 'optionAdded'],
  computed: {
    mode() {
      if (Array.isArray(this.metadata?.tree) && this.metadata.tree.length > 0) return 'tree';
      if (this.metadata?.open === true || this.metadata?.open === 'true') return 'open';
      return 'flat';
    }
  }
};
</script>
