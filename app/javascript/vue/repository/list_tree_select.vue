<template>
  <!-- Nested menu for a list or checklist column with a `tree` and/or an ontology binding (fork; plans nested-lists v2, ontology-menus v4):
       curated groups expand to their options; "Browse ontology" lazy-loads the real hierarchy one level at a time; typing searches the
       options (label or ID) and the ontology (labels, synonyms, IDs). Multi-select (checklist) keeps the menu open and shows checkboxes. -->
  <div v-click-outside="close" class="w-full focus:outline-none" data-obt-list="tree" :data-obt-multiple="multiple ? 'true' : null" @keydown="onKey">
    <div ref="field" tabindex="0" role="combobox" :aria-expanded="isOpen ? 'true' : 'false'" aria-haspopup="tree"
         class="px-3 py-1 rounded flex items-center cursor-pointer grow"
         :class="[{ 'border border-solid !border-sn-light-grey': !borderless, '!border-sn-science-blue': isOpen && !borderless,
                    'pl-0': borderless, '!items-start py-2': wrapLabel }]"
         :style="sizeStyle" @click="toggle" @keydown.enter.prevent.stop="toggle">
      <div v-if="selectedLabel" data-obt-list-value :class="wrapLabel ? 'whitespace-normal break-words !leading-normal' : 'truncate'">
        {{ selectedLabel }}
      </div>
      <div v-else class="text-sn-grey truncate">{{ placeholder || i18n.t('general.select_dropdown.placeholder') }}</div>
      <i v-if="clearable && selectedIds.length > 0" class="sn-icon ml-auto sn-icon-close" data-obt-list-clear
         :class="{ 'self-start leading-normal': wrapLabel }" @click.stop="clear"></i>
      <i v-else class="sn-icon ml-auto" :class="[isOpen ? 'sn-icon-up' : 'sn-icon-down', { 'self-start leading-normal': wrapLabel }]"></i>
    </div>
    <teleport to="body" v-if="isOpen">
      <!-- teleported to <body>: its key events do not bubble to the root, so it handles them itself -->
      <div ref="flyout" class="sn-select-dropdown bg-white inline-block sn-shadow-menu-sm rounded fixed z-[3000] max-w-[min(32rem,calc(100vw-1rem))]" data-obt-list-flyout
           @keydown="onKey">
        <div class="p-2.5 pb-1">
          <input ref="search" v-model="query" type="text" data-obt-list-search
                 class="w-full border border-solid border-sn-light-grey rounded px-2 py-1 outline-none text-sm"
                 :placeholder="ontology ? i18n.t('repositories.ontology.search_placeholder', { defaultValue: 'Search by name, synonym or ID (e.g. UBERON:0002107)' }) : i18n.t('repositories.list_options.search')"
                 @input="focused = 0" />
        </div>
        <div v-if="error" class="px-3 pb-1 text-xs text-sn-alert-passion" data-obt-list-error>{{ error }}</div>
        <div ref="scroll" role="tree" :aria-multiselectable="multiple ? 'true' : null" class="p-2.5 pt-1 flex flex-col max-h-80 overflow-y-auto text-sm">
          <template v-for="(entry, i) in visible" :key="entry.key">
            <!-- curated group, or the "Browse ontology" branch -->
            <button v-if="entry.kind === 'group' || entry.kind === 'browse'" type="button" role="treeitem"
                    :data-obt-list-group="entry.kind === 'group' ? '' : null" :data-obt-list-browse="entry.kind === 'browse' ? '' : null"
                    :aria-expanded="isExpanded(entry.key) ? 'true' : 'false'"
                    :aria-label="i18n.t(isExpanded(entry.key) ? 'repositories.list_options.collapse' : 'repositories.list_options.expand', { group: entry.label })"
                    class="py-1.5 px-2 rounded flex items-center gap-2 text-left font-semibold border-0 bg-transparent hover:bg-sn-super-light-grey w-full"
                    :class="{ '!bg-sn-super-light-grey': focused === i, 'pl-6': entry.depth > 0, 'mt-1 border-t border-solid !border-sn-light-grey': entry.kind === 'browse' }"
                    @mousedown.prevent @click.stop="clickGroup(entry.key)">
              <i class="sn-icon sn-icon-right shrink-0 transition-transform" :class="{ 'rotate-90': isExpanded(entry.key) }"></i>
              <span>{{ entry.label }}</span>
              <span v-if="entry.kind === 'group'" class="ml-auto text-sn-grey font-normal">{{ entry.count }}</span>
            </button>
            <!-- a node of the ontology hierarchy (browse): chevron expands it, clicking the name picks the term -->
            <div v-else-if="entry.kind === 'node'" role="treeitem" data-obt-list-node :data-curie="entry.term.curie"
                 :aria-expanded="entry.term.has_children ? (isExpanded(entry.key) ? 'true' : 'false') : null"
                 class="py-1 px-2 rounded flex items-center gap-1.5 cursor-pointer hover:bg-sn-super-light-grey"
                 :class="{ '!bg-sn-super-light-grey': focused === i }" :style="{ paddingLeft: `${0.5 + entry.depth * 1}rem` }"
                 :title="`${entry.term.label} (${entry.term.curie})`" @mousedown.prevent>
              <button v-if="entry.term.has_children" type="button" data-obt-list-node-toggle
                      class="border-0 bg-transparent p-0 leading-none text-sn-grey hover:text-sn-black shrink-0"
                      :aria-label="i18n.t(isExpanded(entry.key) ? 'repositories.list_options.collapse' : 'repositories.list_options.expand', { group: entry.term.label })"
                      @click.stop="toggleNode(entry)">
                <i class="sn-icon sn-icon-right transition-transform" :class="{ 'rotate-90': isExpanded(entry.key) }"></i>
              </button>
              <span v-else class="w-4 shrink-0"></span>
              <span v-if="multiple" class="sci-checkbox-container shrink-0 pointer-events-none"><input type="checkbox" class="sci-checkbox" tabindex="-1" :checked="isTermSelected(entry.term)" /><span class="sci-checkbox-label"></span></span>
              <span class="min-w-0 [overflow-wrap:anywhere] [word-break:normal]" data-obt-list-node-label @click.stop="pick(entry.term)">{{ entry.term.label }}</span>
              <span v-if="ontology === 'anatomy' && entry.term.relation" class="text-xs text-sn-grey shrink-0" data-obt-list-relation>
                {{ relationLabel(entry.term.relation) }}
              </span>
              <span class="ml-auto text-xs text-sn-grey shrink-0">{{ entry.term.curie }}</span>
            </div>
            <div v-else-if="entry.kind === 'loading'" class="py-1 text-xs text-sn-grey" :style="{ paddingLeft: `${0.5 + entry.depth * 1}rem` }">
              {{ i18n.t('repositories.ontology.loading', { defaultValue: 'Loading…' }) }}
            </div>
            <!-- a search hit from the ontology that is not an option yet -->
            <div v-else-if="entry.kind === 'term'" role="treeitem" data-obt-list-term :data-curie="entry.term.curie"
                 class="py-1.5 px-2 rounded cursor-pointer hover:bg-sn-super-light-grey flex gap-1.5"
                 :class="{ '!bg-sn-super-light-grey': focused === i }" @click.stop="pick(entry.term)">
              <span v-if="multiple" class="sci-checkbox-container shrink-0 pointer-events-none"><input type="checkbox" class="sci-checkbox" tabindex="-1" :checked="false" /><span class="sci-checkbox-label"></span></span>
              <span class="min-w-0">
                <span class="block text-xs text-sn-grey">{{ termPath(entry.term) }}</span>
                <span class="break-words">{{ entry.term.label }}</span>
                <span class="text-xs text-sn-grey"> · {{ entry.term.curie }}</span>
              </span>
            </div>
            <!-- an option of the column -->
            <div v-else role="treeitem" data-obt-list-option :data-value="entry.option[0]" :data-curie="entry.option[2] || null" :title="entry.title"
                 :aria-selected="isSelected(entry.option[0]) ? 'true' : 'false'"
                 class="py-1.5 px-2 rounded cursor-pointer hover:bg-sn-super-light-grey flex gap-1.5"
                 :class="[{ '!bg-sn-super-light-blue': isSelected(entry.option[0]) && focused !== i && !multiple, '!bg-sn-super-light-grey': focused === i },
                          query ? 'pl-2' : (entry.depth > 1 ? 'pl-14' : 'pl-8')]"
                 @click.stop="select(entry.option[0])">
              <span v-if="multiple" class="sci-checkbox-container shrink-0 pointer-events-none"><input type="checkbox" class="sci-checkbox" tabindex="-1" :checked="isSelected(entry.option[0])" /><span class="sci-checkbox-label"></span></span>
              <span class="min-w-0">
                <span v-if="query" class="block text-xs text-sn-grey">{{ entry.path.join(' › ') }}</span>
                <span class="break-words">{{ entry.option[1] }}</span>
                <span v-if="query && entry.option[2]" class="text-xs text-sn-grey"> · {{ entry.option[2] }}</span>
              </span>
            </div>
          </template>
          <div v-if="searching" class="text-sn-grey text-xs py-1">{{ i18n.t('repositories.ontology.searching', { defaultValue: 'Searching the ontology…' }) }}</div>
          <div v-if="visible.length === 0 && !searching" class="text-sn-grey text-center py-2.5">{{ i18n.t('repositories.list_options.no_match') }}</div>
        </div>
      </div>
    </teleport>
  </div>
</template>

<script>
import { vOnClickOutside } from '@vueuse/components';
import axios from '../../packs/custom_axios';
import FixedFlyoutMixin from '../shared/mixins/fixed_flyout.js';
import { buildGroups, flattenGroups, squish, normalizeItems, normalizeCurie } from './list_menu_utils.js';

const BROWSE_KEY = 'browse';

export default {
  name: 'ListTreeSelect',
  mixins: [FixedFlyoutMixin],
  directives: { 'click-outside': vOnClickOutside },
  props: {
    items: { type: Array, default: () => [] }, // [[id, label, curie?]]
    tree: { type: Array, default: () => [] },
    value: { type: [Number, String, Array], default: null }, // an id, or an array of ids when `multiple`
    multiple: { type: Boolean, default: false },
    ontology: { type: String, default: null }, // 'anatomy' | 'cell' | null
    columnId: { type: [Number, String], default: null },
    addOptionUrl: { type: String, default: null },
    clearable: { type: Boolean, default: true },
    borderless: { type: Boolean, default: false },
    wrapLabel: { type: Boolean, default: false },
    placeholder: { type: String, default: null },
    size: { type: String, default: 'md' }
  },
  emits: ['change', 'optionAdded', 'open', 'close'],
  data() {
    return {
      isOpen: false, query: '', expanded: {}, focused: -1, fixedWidth: false,
      position: 'left', // read by FixedFlyoutMixin; 'right' when the field sits in the right half, so the menu has room to the left
      remote: [], searching: false, searchSeq: 0, searchTimer: null,
      children: {}, // node curie ('' = roots) -> [terms]
      loadingNodes: {}, error: null, adding: false,
      pending: null // multiple: the ticks made while the menu is open, saved once on close (as the shared dropdown does)
    };
  },
  computed: {
    sizeStyle() { return this.size === 'sm' ? 'min-height: 32px' : 'min-height: 40px'; },
    options() { return normalizeItems(this.items); },
    valueIds() {
      if (this.multiple) return (Array.isArray(this.value) ? this.value : []).map(Number).filter(Number.isFinite);
      return this.value === null || this.value === undefined || this.value === '' ? [] : [Number(this.value)];
    },
    selectedIds() { return this.multiple && this.pending ? this.pending : this.valueIds; },
    groups() { return buildGroups(this.options, this.tree || [], this.i18n.t('repositories.list_options.other_group')); },
    selectedLabel() {
      return this.selectedIds.map((id) => (this.options.find((o) => o[0] === id) || [])[1]).filter(Boolean).join(', ');
    },
    // what the menu shows, in order
    visible() {
      const q = squish(this.query).toLowerCase();
      if (q) {
        const curieQ = normalizeCurie(this.query);
        const local = flattenGroups(this.groups)
          .filter(({ option }) => option[1].toLowerCase().includes(q) || (option[2] && (option[2] === curieQ || option[2].toLowerCase().includes(q))))
          .map(({ option, path }) => ({ kind: 'option', key: `o${option[0]}`, option, path, depth: path.length, title: `${path.join(' › ')} › ${option[1]}` }));
        const have = new Set(this.options.map((o) => o[2]).filter(Boolean));
        const remote = this.remote.filter((t) => !have.has(t.curie)).map((term) => ({ kind: 'term', key: `t${term.curie}`, term }));
        return local.concat(remote);
      }
      const rows = [];
      const walk = (groups, depth, parentKey) => groups.forEach((group) => {
        const key = `${parentKey}/${group.label}`;
        rows.push({ kind: 'group', key, label: group.label, depth, count: flattenGroups([group]).length });
        if (!this.isExpanded(key)) return;
        group.options.forEach((option) => rows.push({ kind: 'option', key: `o${option[0]}`, option, path: [], depth: depth + 1, title: option[1] }));
        walk(group.groups, depth + 1, key);
      });
      walk(this.groups, 0, '');
      if (this.ontology) {
        rows.push({ kind: 'browse', key: BROWSE_KEY, label: this.i18n.t('repositories.ontology.browse', { defaultValue: 'Browse ontology' }), depth: 0 });
        if (this.isExpanded(BROWSE_KEY)) this.nodeRows('', 1, rows);
      }
      return rows;
    }
  },
  watch: {
    query(text) {
      clearTimeout(this.searchTimer);
      this.remote = [];
      const q = squish(text);
      if (!this.ontology || !this.columnId || q.length < 2) { this.searching = false; return; }
      this.searching = true;
      this.searchTimer = setTimeout(() => this.searchOntology(q), 250);
    }
  },
  mounted() {
    window.addEventListener('sn-select-dropdown:open', this.closeOnOtherOpen);
    document.addEventListener('keydown', this.onStrayKey);
  },
  beforeUnmount() {
    window.removeEventListener('sn-select-dropdown:open', this.closeOnOtherOpen);
    document.removeEventListener('keydown', this.onStrayKey);
    clearTimeout(this.searchTimer);
  },
  methods: {
    isExpanded(key) { return !!this.expanded[key]; },
    isSelected(id) { return this.selectedIds.includes(Number(id)); },
    isTermSelected(term) { const o = this.options.find((x) => x[2] === term.curie); return !!o && this.isSelected(o[0]); },
    relationLabel(relation) {
      return relation === 'part_of'
        ? this.i18n.t('repositories.ontology.part_of', { defaultValue: 'part of' })
        : this.i18n.t('repositories.ontology.is_a', { defaultValue: 'is a' });
    },
    termPath(term) { return Array.isArray(term.path) ? term.path.join(' › ') : (term.path || ''); },
    nodeRows(curie, depth, rows) {
      const list = this.children[curie];
      if (!list) { rows.push({ kind: 'loading', key: `l${curie}`, depth }); return; }
      list.forEach((term) => {
        const key = `n${curie}>${term.curie}`;
        rows.push({ kind: 'node', key, term, depth });
        if (term.has_children && this.isExpanded(key)) this.nodeRows(term.curie, depth + 1, rows);
      });
    },
    toggleGroup(key) {
      this.expanded = { ...this.expanded, [key]: !this.expanded[key] };
      if (key === BROWSE_KEY && this.expanded[key]) this.loadChildren('');
    },
    toggleNode(entry) {
      this.expanded = { ...this.expanded, [entry.key]: !this.expanded[entry.key] };
      if (this.expanded[entry.key]) this.loadChildren(entry.term.curie);
    },
    // a click on a group header keeps typing in the search box (focus back), and keyboard focus on that header
    clickGroup(key) {
      this.toggleGroup(key);
      this.focused = this.visible.findIndex((entry) => entry.key === key);
      this.$nextTick(() => this.$refs.search?.focus());
    },
    loadChildren(curie) {
      if (this.children[curie] || this.loadingNodes[curie] || !this.columnId) return;
      this.loadingNodes = { ...this.loadingNodes, [curie]: true };
      const params = { column_id: this.columnId };
      if (curie) params.node = curie;
      axios.get('/obt/ontology/children', { params })
        .then(({ data }) => { this.children = { ...this.children, [curie]: Array.isArray(data) ? data : [] }; })
        .catch(() => { this.children = { ...this.children, [curie]: [] }; this.error = this.i18n.t('repositories.ontology.load_error', { defaultValue: 'The ontology could not be loaded.' }); })
        .finally(() => { const next = { ...this.loadingNodes }; delete next[curie]; this.loadingNodes = next; });
    },
    searchOntology(q) {
      const seq = this.searchSeq + 1;
      this.searchSeq = seq;
      axios.get('/obt/ontology/search', { params: { column_id: this.columnId, q } })
        .then(({ data }) => { if (seq === this.searchSeq) this.remote = Array.isArray(data) ? data : []; })
        .catch(() => { if (seq === this.searchSeq) this.remote = []; })
        .finally(() => { if (seq === this.searchSeq) this.searching = false; });
    },
    open() {
      if (this.isOpen) return;
      this.isOpen = true;
      this.query = '';
      this.error = null;
      this.pending = this.multiple ? this.valueIds.slice() : null;
      const fieldRect = this.$refs.field?.getBoundingClientRect();
      this.position = fieldRect && fieldRect.left > window.innerWidth / 2 ? 'right' : 'left';
      // the groups holding the current value(s) start expanded
      this.expanded = {};
      const walk = (groups, parentKey) => groups.forEach((group) => {
        const key = `${parentKey}/${group.label}`;
        if (flattenGroups([group]).some(({ option }) => this.isSelected(option[0]))) this.expanded[key] = true;
        walk(group.groups, key);
      });
      walk(this.groups, '');
      this.focused = 0;
      window.dispatchEvent(new CustomEvent('sn-select-dropdown:open', { detail: this }));
      this.$emit('open');
      this.$nextTick(() => this.$refs.search?.focus());
    },
    close(e) {
      if (e && e.target?.closest && e.target.closest('.sn-select-dropdown')) return;
      if (!this.isOpen) return;
      this.isOpen = false;
      if (this.multiple && this.pending) {
        const next = this.pending;
        this.pending = null;
        const changed = next.length !== this.valueIds.length || next.some((id) => !this.valueIds.includes(id));
        if (changed) this.$emit('change', next);
      }
      this.$emit('close');
    },
    closeOnOtherOpen(e) { if (e.detail !== this) this.close(); },
    toggle() { if (this.isOpen) this.close(); else this.open(); },
    // single: choose and close; multiple: toggle the option, the menu stays open
    // Escape that reached the page (focus left the menu, e.g. after a click on a row): still closes, and saves the ticks
    onStrayKey(e) {
      if (this.isOpen && e.key === 'Escape' && !e.defaultPrevented) { e.preventDefault(); this.close(); }
    },
    select(id) {
      const n = Number(id);
      if (this.multiple) {
        // the menu stays open; the ticks are saved once when it closes
        this.pending = this.isSelected(n) ? this.selectedIds.filter((x) => x !== n) : this.selectedIds.concat([n]);
        this.$nextTick(() => this.$refs.search?.focus({ preventScroll: true })); // keys (Escape, arrows) keep reaching the menu
        return;
      }
      this.close();
      if (n !== Number(this.value)) this.$emit('change', n);
      this.$nextTick(() => this.$refs.field?.focus());
    },
    // an ontology term: its option if the column has it, else added to the column (with its CURIE) and then chosen
    pick(term) {
      const existing = this.options.find((o) => o[2] === term.curie);
      if (existing) { this.select(existing[0]); return; }
      if (!this.addOptionUrl) {
        this.error = this.i18n.t('repositories.ontology.cannot_add', { defaultValue: 'This term is not an option of the column yet, and you cannot add options.' });
        return;
      }
      if (this.adding) return;
      this.adding = true;
      this.error = null;
      axios.post(this.addOptionUrl, { label: term.label, curie: term.curie })
        .then(({ data }) => {
          const option = [Number(data.id), data.label, data.curie || term.curie];
          if (this.multiple) {
            // adding an option refreshes the table cell, which would drop unsaved ticks: save them now, with the new term
            const next = this.selectedIds.filter((x) => x !== option[0]).concat([option[0]]);
            this.pending = next;
            this.$emit('change', next);
            this.$emit('optionAdded', option);
            return;
          }
          this.$emit('optionAdded', option);
          this.$nextTick(() => this.select(option[0]));
        })
        .catch((err) => { this.error = err?.response?.data?.error || this.i18n.t('repositories.ontology.add_error', { defaultValue: 'The term could not be added.' }); })
        .finally(() => { this.adding = false; });
    },
    clear() { this.pending = null; this.$emit('change', this.multiple ? [] : null); },
    scrollToFocused() {
      this.$nextTick(() => {
        const el = this.$refs.scroll?.querySelectorAll('[role="treeitem"]')[this.focused];
        el?.scrollIntoView?.({ block: 'nearest' });
      });
    },
    // keys stay inside the menu while it is open (AG Grid must not move the cell focus)
    onKey(e) {
      if (!this.isOpen) {
        if (['ArrowDown', 'Enter', ' '].includes(e.key) && e.target === this.$refs.field) { e.preventDefault(); e.stopPropagation(); this.open(); }
        return;
      }
      const entry = this.visible[this.focused];
      const keys = ['ArrowDown', 'ArrowUp', 'ArrowLeft', 'ArrowRight', 'Enter', 'Escape'];
      if (!keys.includes(e.key)) return;
      e.stopPropagation();
      if (e.key === 'Escape') { e.preventDefault(); this.close(); this.$refs.field?.focus(); return; }
      if (e.key === 'ArrowDown') { e.preventDefault(); this.focused = Math.min(this.visible.length - 1, this.focused + 1); this.scrollToFocused(); return; }
      if (e.key === 'ArrowUp') { e.preventDefault(); this.focused = Math.max(0, this.focused - 1); this.scrollToFocused(); return; }
      if (!entry) return;
      const expandable = entry.kind === 'group' || entry.kind === 'browse';
      if (e.key === 'ArrowRight') {
        e.preventDefault();
        if (expandable && !this.isExpanded(entry.key)) this.toggleGroup(entry.key);
        if (entry.kind === 'node' && entry.term.has_children && !this.isExpanded(entry.key)) this.toggleNode(entry);
        return;
      }
      if (e.key === 'ArrowLeft') {
        e.preventDefault();
        if (expandable && this.isExpanded(entry.key)) this.toggleGroup(entry.key);
        if (entry.kind === 'node' && this.isExpanded(entry.key)) this.toggleNode(entry);
        return;
      }
      if (e.key === 'Enter') {
        e.preventDefault();
        if (expandable) this.toggleGroup(entry.key);
        else if (entry.kind === 'node' || entry.kind === 'term') this.pick(entry.term);
        else if (entry.kind === 'option') this.select(entry.option[0]);
      }
    }
  }
};
</script>
