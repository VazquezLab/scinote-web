<template>
  <div id="repository-checklist-value-wrapper" class="flex flex-col min-min-h-[46px] h-auto gap-[6px]">
    <div class="font-inter text-sm font-semibold leading-5 truncate" :title="colName">
      {{ colName }}
    </div>
    <div v-if="canEdit">
      <!-- fork: grouped / ontology menu with checkboxes (column with a tree or an ontology binding) -->
      <ListValueEditor
        v-if="nested"
        :items="settingsItems"
        :metadata="{ tree: listSettings.tree, open: listSettings.open, ontology: listSettings.ontology }"
        :value="selectedIds"
        :multiple="true"
        :columnId="colId"
        :addOptionUrl="listSettings.add_option_path"
        :clearable="true"
        size="sm"
        :placeholder="i18n.t('repositories.item_card.dropdown_placeholder')"
        @change="handleChange"
        @optionAdded="optionAdded"
      />
      <select-dropdown
        v-else
        @change="handleChange"
        :options="availableChecklistItems"
        :value="selectedIds"
        :with-checkboxes="true"
        :multiple="true"
        :clearable="true"
        :searchable="true"
        :size="'sm'"
        >
      </select-dropdown>
    </div>
    <div v-else-if="colVal && colVal.length > 0"
         class="text-sn-dark-grey font-inter text-sm font-normal leading-5 w-[370px] overflow-x-auto flex flex-wrap gap-1">
      <span v-for="(checklistItem, index) in colVal"
            :key="index"
            :id="`checklist-item-${index}`"
            class="flex w-fit break-words">
        {{
          index + 1 === colVal.length
            ? checklistItem?.label
            : `${checklistItem?.label} |`
        }}
      </span>
    </div>
    <div v-else
         class="text-sn-dark-grey font-inter text-sm font-normal leading-5">
      {{ i18n.t("repositories.item_card.repository_checklist_value.no_checklist") }}
    </div>
    <!-- fork: the chosen values' UBERON / CL IDs, linked to the terms' pages (ontology-bound columns) -->
    <!-- fork (owner 2026-12-31): each value's ontology ID, always visible but secondary: one small, muted line per value -->
    <div v-if="cardTerms.length > 0" class="mt-0.5 flex flex-col text-xs leading-snug text-sn-grey" data-obt-card-curie>
      <span v-for="term in cardTerms" :key="`${term.label}|${term.curie}`" class="break-words">
        <span>{{ term.label }}: </span>
        <a v-if="term.curie" :href="purlFor(term.curie)" target="_blank" rel="noopener noreferrer"
           class="text-sn-science-blue hover:text-sn-science-blue" data-obt-curie-link>{{ term.curie }}</a>
        <span v-else data-obt-lab-term>{{ i18n.t('repositories.ontology.lab_term_no_id', { defaultValue: 'lab term (no ontology ID)' }) }}</span>
      </span>
    </div>
  </div>
</template>

<script>
import axios from '../../../packs/custom_axios';
import SelectDropdown from '../../shared/select_dropdown.vue';
import ListValueEditor from '../../repository/list_value_editor.vue';
import { LIST_OPTION_ADDED } from '../../repository/renderers/custom_cells_renderer/list_value.vue';
import { normalizeItems, ontologyScope, purlFor } from '../../repository/list_menu_utils.js';
import repositoryValueMixin from './mixins/repository_value.js';

export default {
  name: 'RepositoryChecklistValue',
  mixins: [repositoryValueMixin],
  components: { 'select-dropdown': SelectDropdown, ListValueEditor },
  props: {
    data_type: String,
    colId: Number,
    colName: String,
    colVal: Array,
    optionsPath: String,
    listSettings: { type: Object, default: null }, // fork: tree / open / ontology, items [[id, label, curie]], add path
    canEdit: Boolean
  },
  data() {
    return {
      id: null,
      isLoading: false,
      availableChecklistItems: [],
      selectedIds: [],
      settingsItems: []
    };
  },
  computed: {
    nested() {
      const s = this.listSettings;
      return !!s && ((Array.isArray(s.tree) && s.tree.length > 0) || !!ontologyScope({ ontology: s.ontology }));
    },
    cardTerms() {
      if (!this.listSettings || !ontologyScope({ ontology: this.listSettings.ontology })) return [];
      return this.selectedIds.map((id) => this.settingsItems.find((item) => item[0] === id)).filter(Boolean)
        .map((item) => ({ label: item[1], curie: item[2] }));
    }
  },
  created() {
    this.settingsItems = normalizeItems(this.listSettings?.items || []);
  },
  mounted() {
    this.fetchChecklistItems();
    if (this.colVal && Array.isArray(this.colVal)) {
      // option ids as integers on every side (fork, plan ontology-menus v4)
      this.selectedIds = this.colVal.map((item) => Number(item.value)).filter(Number.isFinite);
    }
  },
  methods: {
    purlFor,
    fetchChecklistItems() {
      this.isLoading = true;

      axios.get(this.optionsPath).then((response) => {
        const data = response.data;
        if (Array.isArray(data)) {
          this.availableChecklistItems = data.map((option) => [Number(option.value), option.label]);
          return false;
        }

        this.availableChecklistItems = [];
      }).finally(() => {
        this.isLoading = false;
      });
    },
    optionAdded(option) {
      if (!this.settingsItems.some((item) => item[0] === option[0])) this.settingsItems = this.settingsItems.concat([option]);
      window.dispatchEvent(new CustomEvent(LIST_OPTION_ADDED, { detail: { columnId: String(this.colId), option } }));
    },
    handleChange(selectedChecklistItemsIds) {
      if (selectedChecklistItemsIds instanceof Event) {
        return;
      }

      this.selectedIds = (selectedChecklistItemsIds || []).map(Number).filter(Number.isFinite);
      this.update(this.selectedIds);
    }
  }
};
</script>
