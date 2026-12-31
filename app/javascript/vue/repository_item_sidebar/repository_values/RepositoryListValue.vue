<template>
  <div id="repository-list-value-wrapper" class="flex flex-col min-min-h-[46px] h-auto gap-[6px]">
    <div class="font-inter text-sm font-semibold leading-5 truncate" :title="colName">
      {{ colName }}
    </div>
    <div>
      <ListValueEditor
        v-if="listSettings && permissions?.can_manage && !inArchivedRepositoryRow"
        :items="settingsItems"
        :metadata="{ tree: listSettings.tree, open: listSettings.open, ontology: listSettings.ontology }"
        :value="selected"
        :columnId="colId"
        :addOptionUrl="listSettings.add_option_path"
        :clearable="true"
        size="sm"
        :placeholder="i18n.t('repositories.item_card.dropdown_placeholder')"
        :data-e2e="'e2e-IF-repoItemSBcustomColumns-input' + colId"
        @change="changeSelected"
        @optionAdded="optionAdded"
      />
      <SelectDropdown
        v-else-if="permissions?.can_manage && !inArchivedRepositoryRow"
        ref="DropdownSelector"
        @change="changeSelected"
        :value="selected"
        :options="options"
        :searchable="true"
        :clearable="true"
        :size="'sm'"
        :placeholder="i18n.t('repositories.item_card.dropdown_placeholder')"
        :no-options-placeholder="i18n.t('repositories.item_card.dropdown_placeholder')"
        :data-e2e="'e2e-IF-repoItemSBcustomColumns-input' + colId"
      ></SelectDropdown>
      <div v-else-if="text"
           class="text-sn-dark-grey font-inter text-sm font-normal leading-5"
      >
        {{ text }}
      </div>
      <div v-else
           class="text-sn-dark-grey font-inter text-sm font-normal leading-5"
      >
        {{ i18n.t("repositories.item_card.repository_list_value.no_list") }}
      </div>
      <!-- fork: the value's UBERON / CL ID, linked to the term's page (ontology-bound columns) -->
      <!-- fork (owner 2026-12-31): the term's ontology ID, always visible but secondary: one small, muted line -->
      <div v-if="cardTerm" class="mt-0.5 text-xs leading-snug text-sn-grey break-words" data-obt-card-curie>
        <span>{{ cardTerm.label }}: </span>
        <a v-if="cardTerm.curie" :href="purlFor(cardTerm.curie)" target="_blank" rel="noopener noreferrer"
           class="text-sn-science-blue hover:text-sn-science-blue" data-obt-curie-link>{{ cardTerm.curie }}</a>
        <span v-else data-obt-lab-term>{{ i18n.t('repositories.ontology.lab_term_no_id', { defaultValue: 'lab term (no ontology ID)' }) }}</span>
      </div>
    </div>
  </div>
</template>

<script>
import axios from '../../../packs/custom_axios';
import SelectDropdown from '../../shared/select_dropdown.vue';
import ListValueEditor from '../../repository/list_value_editor.vue';
import { LIST_OPTION_ADDED } from '../../repository/renderers/custom_cells_renderer/list_value.vue';
import repositoryValueMixin from './mixins/repository_value.js';
import { normalizeItems, ontologyScope, purlFor } from '../../repository/list_menu_utils.js';

export default {
  name: 'RepositoryListValue',
  components: {
    SelectDropdown,
    ListValueEditor
  },
  mixins: [repositoryValueMixin],
  props: {
    data_type: String,
    colId: Number,
    colName: String,
    colVal: Object,
    optionsPath: String,
    listSettings: { type: Object, default: null }, // fork: nested menu / open list (raw labels, add path)
    permissions: null,
    inArchivedRepositoryRow: Boolean
  },
  data() {
    return {
      id: null,
      text: null,
      selected: null,
      isLoading: true,
      options: [],
      settingsItems: []
    };
  },
  computed: {
    // ontology-bound column: the chosen option with its CURIE (null CURIE = lab term)
    cardTerm() {
      if (!ontologyScope({ ontology: this.listSettings?.ontology })) return null;
      const id = Number(this.selected ?? this.id);
      const option = this.settingsItems.find((item) => item[0] === id);
      return option ? { label: option[1], curie: option[2] } : null;
    }
  },
  created() {
    this.id = this.colVal?.id;
    this.text = this.colVal?.text;
    this.settingsItems = normalizeItems(this.listSettings?.items || []);
  },
  mounted() {
    this.isLoading = true;

    axios.get(this.optionsPath, { params: { all_options: true } }).then((response) => {
      const data = response.data;
      if (Array.isArray(data)) {
        this.options = data.map((option) => {
          const { value, label } = option;
          return [value, label];
        });
        return false;
      }
      this.options = [];
      return true;
    }).finally(() => {
      this.isLoading = false;
      this.selected = this.id;
    });
  },
  methods: {
    purlFor,
    optionAdded(option) {
      if (!this.settingsItems.some((item) => item[0] === option[0])) this.settingsItems = this.settingsItems.concat([option]);
      // the open inventory table offers it at once too
      window.dispatchEvent(new CustomEvent(LIST_OPTION_ADDED, { detail: { columnId: String(this.colId), option } }));
    },
    changeSelected(value) {
      this.selected = value;
      this.update(value);
    }
  }
};
</script>
