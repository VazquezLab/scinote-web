<template>
  <div>
    <div v-if="canManage" class="relative">
      <SelectDropdown
        class="flex w-full"
        :class="wrapValues ? 'min-h-10' : 'h-10'"
        :wrapLabel="wrapValues"
        :searchable="true"
        :options="options"
        :borderless="true"
        :clearable="true"
        size="sm"
        :value="listValue"
        @change="changeValue"
      />
    </div>
    <div v-else>
      {{ selectedOption ? selectedOption[1] : '' }}
    </div>
  </div>
</template>

<script>
import SelectDropdown from '../../../shared/select_dropdown.vue';

export default {
  name: 'ListValue',
  props: {
    params: {
      required: true
    }
  },
  components: {
    SelectDropdown
  },
  computed: {
    // column setting "Wrap long values" (repository_columns.metadata.wrap)
    wrapValues() {
      const wrap = this.params.metadata?.wrap;
      return wrap === true || wrap === 'true';
    },
    options() {
      return this.params.colDef.cellRendererParams.columnItems.map(item => ([
        item.id, item.label
      ]));
    },
    selectedOption() {
      return this.options.find(option => option[0] === this.listValue);
    },
    canManage() {
      return this.params?.data?.permissions?.manage || false;
    }
  },
  created() {
    this.listValue = this.params?.value?.value?.id;
  },
  data: () => ({
    listValue: null
  }),
  methods: {
    changeValue(newValue) {
      this.listValue = newValue;

      this.params.dtComponent.$emit(
        'updateCell',
        this.params.data,
        this.params.colDef,
        newValue
      );
    }
  }
};
</script>
