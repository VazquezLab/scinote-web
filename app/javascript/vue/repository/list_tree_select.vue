<template>
  <!-- Nested menu for a list column with a `tree` (fork, owner 2026-12-30): groups expand to their options; typing searches all options. -->
  <div v-click-outside="close" class="w-full focus:outline-none" data-obt-list="tree" @keydown="onKey">
    <div ref="field" tabindex="0" role="combobox" :aria-expanded="isOpen ? 'true' : 'false'" aria-haspopup="tree"
         class="px-3 py-1 rounded flex items-center cursor-pointer grow"
         :class="[{ 'border border-solid !border-sn-light-grey': !borderless, '!border-sn-science-blue': isOpen && !borderless,
                    'pl-0': borderless, '!items-start py-2': wrapLabel }]"
         :style="sizeStyle" @click="toggle" @keydown.enter.prevent.stop="toggle">
      <div v-if="selectedLabel" data-obt-list-value :class="wrapLabel ? 'whitespace-normal break-words !leading-normal' : 'truncate'">
        {{ selectedLabel }}
      </div>
      <div v-else class="text-sn-grey truncate">{{ placeholder || i18n.t('general.select_dropdown.placeholder') }}</div>
      <i v-if="clearable && value" class="sn-icon ml-auto sn-icon-close" data-obt-list-clear
         :class="{ 'self-start leading-normal': wrapLabel }" @click.stop="clear"></i>
      <i v-else class="sn-icon ml-auto" :class="[isOpen ? 'sn-icon-up' : 'sn-icon-down', { 'self-start leading-normal': wrapLabel }]"></i>
    </div>
    <teleport to="body" v-if="isOpen">
      <!-- teleported to <body>: its key events do not bubble to the root, so it handles them itself -->
      <div ref="flyout" class="sn-select-dropdown bg-white inline-block sn-shadow-menu-sm rounded fixed z-[3000]" data-obt-list-flyout
           @keydown="onKey">
        <div class="p-2.5 pb-1">
          <input ref="search" v-model="query" type="text" data-obt-list-search
                 class="w-full border border-solid border-sn-light-grey rounded px-2 py-1 outline-none text-sm"
                 :placeholder="i18n.t('repositories.list_options.search')" @input="focused = 0" />
        </div>
        <div ref="scroll" role="tree" class="p-2.5 pt-1 flex flex-col max-h-80 overflow-y-auto text-sm">
          <template v-for="(entry, i) in visible" :key="entry.key">
            <button v-if="entry.kind === 'group'" type="button" role="treeitem" data-obt-list-group
                    :aria-expanded="isExpanded(entry.key) ? 'true' : 'false'"
                    :aria-label="i18n.t(isExpanded(entry.key) ? 'repositories.list_options.collapse' : 'repositories.list_options.expand', { group: entry.label })"
                    class="py-1.5 px-2 rounded flex items-center gap-2 text-left font-semibold border-0 bg-transparent hover:bg-sn-super-light-grey w-full"
                    :class="{ '!bg-sn-super-light-grey': focused === i, 'pl-6': entry.depth > 0 }"
                    @mousedown.prevent @click.stop="clickGroup(entry.key)">
              <i class="sn-icon sn-icon-right shrink-0 transition-transform" :class="{ 'rotate-90': isExpanded(entry.key) }"></i>
              <span>{{ entry.label }}</span>
              <span class="ml-auto text-sn-grey font-normal">{{ entry.count }}</span>
            </button>
            <div v-else role="treeitem" data-obt-list-option :data-value="entry.option[0]" :title="entry.title"
                 class="py-1.5 px-2 rounded cursor-pointer hover:bg-sn-super-light-grey"
                 :class="[{ '!bg-sn-super-light-blue': entry.option[0] === value && focused !== i, '!bg-sn-super-light-grey': focused === i },
                          query ? 'pl-2' : (entry.depth > 1 ? 'pl-14' : 'pl-8')]"
                 @click.stop="select(entry.option[0])">
              <div v-if="query" class="text-xs text-sn-grey">{{ entry.path.join(' › ') }}</div>
              <div class="break-words">{{ entry.option[1] }}</div>
            </div>
          </template>
          <div v-if="visible.length === 0" class="text-sn-grey text-center py-2.5">{{ i18n.t('repositories.list_options.no_match') }}</div>
        </div>
      </div>
    </teleport>
  </div>
</template>

<script>
import { vOnClickOutside } from '@vueuse/components';
import FixedFlyoutMixin from '../shared/mixins/fixed_flyout.js';
import { buildGroups, flattenGroups, squish } from './list_menu_utils.js';

export default {
  name: 'ListTreeSelect',
  mixins: [FixedFlyoutMixin],
  directives: { 'click-outside': vOnClickOutside },
  props: {
    items: { type: Array, default: () => [] }, // [[id, label]]
    tree: { type: Array, default: () => [] },
    value: { type: [Number, String], default: null },
    clearable: { type: Boolean, default: true },
    borderless: { type: Boolean, default: false },
    wrapLabel: { type: Boolean, default: false },
    placeholder: { type: String, default: null },
    size: { type: String, default: 'md' }
  },
  emits: ['change', 'open', 'close'],
  data() {
    return { isOpen: false, query: '', expanded: {}, focused: -1, fixedWidth: false };
  },
  computed: {
    sizeStyle() { return this.size === 'sm' ? 'min-height: 32px' : 'min-height: 40px'; },
    groups() { return buildGroups(this.items, this.tree, this.i18n.t('repositories.list_options.other_group')); },
    selectedLabel() { return (this.items.find((item) => item[0] === this.value) || [])[1] || ''; },
    // what the menu shows, in order: group headers (+ their options when expanded), or the search hits with their group path
    visible() {
      const q = squish(this.query).toLowerCase();
      if (q) {
        return flattenGroups(this.groups)
          .filter(({ option }) => option[1].toLowerCase().includes(q))
          .map(({ option, path }) => ({ kind: 'option', key: `o${option[0]}`, option, path, depth: path.length, title: `${path.join(' › ')} › ${option[1]}` }));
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
      return rows;
    }
  },
  mounted() { window.addEventListener('sn-select-dropdown:open', this.closeOnOtherOpen); },
  beforeUnmount() { window.removeEventListener('sn-select-dropdown:open', this.closeOnOtherOpen); },
  methods: {
    isExpanded(key) { return !!this.expanded[key]; },
    toggleGroup(key) { this.expanded = { ...this.expanded, [key]: !this.expanded[key] }; },
    // a click on a group header keeps typing in the search box (focus back), and keyboard focus on that header
    clickGroup(key) {
      this.toggleGroup(key);
      this.focused = this.visible.findIndex((entry) => entry.key === key);
      this.$nextTick(() => this.$refs.search?.focus());
    },
    open() {
      if (this.isOpen) return;
      this.isOpen = true;
      this.query = '';
      // the group holding the current value starts expanded
      this.expanded = {};
      const walk = (groups, parentKey) => groups.forEach((group) => {
        const key = `${parentKey}/${group.label}`;
        if (flattenGroups([group]).some(({ option }) => option[0] === this.value)) this.expanded[key] = true;
        walk(group.groups, key);
      });
      walk(this.groups, '');
      this.focused = 0;
      window.dispatchEvent(new CustomEvent('sn-select-dropdown:open', { detail: this }));
      this.$nextTick(() => this.$refs.search?.focus());
    },
    close(e) {
      if (e && e.target?.closest && e.target.closest('.sn-select-dropdown')) return;
      if (!this.isOpen) return;
      this.isOpen = false;
      this.$emit('close');
    },
    closeOnOtherOpen(e) { if (e.detail !== this) this.close(); },
    toggle() { if (this.isOpen) this.close(); else this.open(); },
    select(id) {
      this.close();
      if (id !== this.value) this.$emit('change', id);
      this.$nextTick(() => this.$refs.field?.focus());
    },
    clear() { this.$emit('change', null); },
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
      if (e.key === 'ArrowRight' && entry.kind === 'group') { e.preventDefault(); if (!this.isExpanded(entry.key)) this.toggleGroup(entry.key); return; }
      if (e.key === 'ArrowLeft' && entry.kind === 'group') { e.preventDefault(); if (this.isExpanded(entry.key)) this.toggleGroup(entry.key); return; }
      if (e.key === 'Enter') {
        e.preventDefault();
        if (entry.kind === 'group') this.toggleGroup(entry.key);
        else this.select(entry.option[0]);
      }
    }
  }
};
</script>
