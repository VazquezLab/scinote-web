<template>
  <!-- Open list (fork, owner 2026-12-30), e.g. Species: type to get at most 5 suggestions; a value that does not exist yet can be added. -->
  <div v-click-outside="cancel" class="w-full" data-obt-list="open" @keydown="onKey">
    <div ref="field" class="px-3 py-1 rounded flex items-center grow"
         :class="[{ 'border border-solid !border-sn-light-grey': !borderless, '!border-sn-science-blue': isOpen && !borderless, 'pl-0': borderless,
                    '!items-start py-2': wrapLabel && !isOpen }]"
         :style="sizeStyle">
      <input v-if="isOpen" ref="input" v-model="query" type="text" role="combobox" aria-autocomplete="list" aria-expanded="true"
             data-obt-list-input class="w-full bg-transparent border-0 outline-none pl-0 placeholder:text-sn-grey"
             :placeholder="i18n.t('repositories.list_options.type_to_search')" @input="focused = 0" />
      <div v-else tabindex="0" role="combobox" aria-expanded="false" class="w-full cursor-text"
           :class="wrapLabel ? 'whitespace-normal break-words !leading-normal' : 'truncate'" data-obt-list-value
           @click="open" @focus="open">
        <span v-if="selectedLabel">{{ selectedLabel }}</span>
        <span v-else class="text-sn-grey">{{ placeholder || i18n.t('repositories.list_options.type_to_search') }}</span>
      </div>
      <i v-if="clearable && value && !isOpen" class="sn-icon ml-auto sn-icon-close cursor-pointer" data-obt-list-clear
         :class="{ 'self-start leading-normal': wrapLabel }" @click.stop="clear"></i>
    </div>
    <teleport to="body" v-if="isOpen && squishedQuery">
      <div ref="flyout" class="sn-select-dropdown bg-white inline-block sn-shadow-menu-sm rounded fixed z-[3000]" data-obt-list-flyout>
        <div role="listbox" class="p-2.5 flex flex-col text-sm">
          <div v-for="(row, i) in rows" :key="row.key" role="option" :aria-selected="focused === i ? 'true' : 'false'"
               class="py-1.5 px-2 rounded cursor-pointer hover:bg-sn-super-light-grey break-words"
               :class="{ '!bg-sn-super-light-grey': focused === i, 'font-semibold text-sn-blue': row.kind === 'add' }"
               :data-obt-list-suggestion="row.kind === 'option' ? '' : null" :data-obt-list-add="row.kind === 'add' ? '' : null"
               @mousedown.prevent @click.stop="choose(row)">
            {{ row.kind === 'add' ? i18n.t('repositories.list_options.add', { value: squishedQuery }) : row.option[1] }}
          </div>
          <div v-if="error" class="text-sn-alert-passion py-1.5 px-2" data-obt-list-error>{{ error }}</div>
        </div>
      </div>
    </teleport>
  </div>
</template>

<script>
import { vOnClickOutside } from '@vueuse/components';
import axios from '../../packs/custom_axios.js';
import FixedFlyoutMixin from '../shared/mixins/fixed_flyout.js';
import { exactOption, rankSuggestions, squish } from './list_menu_utils.js';

export default {
  name: 'ListOpenCombobox',
  mixins: [FixedFlyoutMixin],
  directives: { 'click-outside': vOnClickOutside },
  props: {
    items: { type: Array, default: () => [] }, // [[id, label]]
    value: { type: [Number, String], default: null },
    addOptionUrl: { type: String, default: null },
    clearable: { type: Boolean, default: true },
    borderless: { type: Boolean, default: false },
    wrapLabel: { type: Boolean, default: false },
    placeholder: { type: String, default: null },
    size: { type: String, default: 'md' }
  },
  emits: ['change', 'optionAdded', 'open', 'close'],
  data() {
    return { isOpen: false, query: '', focused: 0, error: null, saving: false, fixedWidth: false };
  },
  computed: {
    sizeStyle() { return this.size === 'sm' ? 'min-height: 32px' : 'min-height: 40px'; },
    selectedLabel() { return (this.items.find((item) => item[0] === this.value) || [])[1] || ''; },
    squishedQuery() { return squish(this.query); },
    rows() {
      const suggestions = rankSuggestions(this.items, this.query, 5).map((option) => ({ kind: 'option', key: `o${option[0]}`, option }));
      const exact = exactOption(this.items, this.query);
      if (this.squishedQuery && !exact && this.addOptionUrl) suggestions.push({ kind: 'add', key: 'add' });
      return suggestions;
    }
  },
  watch: {
    squishedQuery() { this.error = null; this.$nextTick(() => this.setPosition()); }
  },
  mounted() { window.addEventListener('sn-select-dropdown:open', this.closeOnOtherOpen); },
  beforeUnmount() { window.removeEventListener('sn-select-dropdown:open', this.closeOnOtherOpen); },
  methods: {
    open() {
      if (this.isOpen) return;
      this.isOpen = true;
      this.query = '';
      this.focused = 0;
      this.error = null;
      window.dispatchEvent(new CustomEvent('sn-select-dropdown:open', { detail: this }));
      this.$nextTick(() => this.$refs.input?.focus());
    },
    // Escape / click outside: nothing is saved, the cell keeps its value (half-typed text is never added)
    cancel(e) {
      if (e && e.target?.closest && e.target.closest('.sn-select-dropdown')) return;
      if (!this.isOpen) return;
      this.isOpen = false;
      this.query = '';
      this.$emit('close');
    },
    closeOnOtherOpen(e) { if (e.detail !== this) this.cancel(); },
    clear() { this.$emit('change', null); },
    async choose(row) {
      if (!row || this.saving) return;
      if (row.kind === 'option') { this.finish(row.option[0]); return; }
      const text = this.squishedQuery;
      const exact = exactOption(this.items, text);
      if (exact) { this.finish(exact[0]); return; }
      this.saving = true;
      try {
        const { data } = await axios.post(this.addOptionUrl, { data: text });
        const option = [data.value, data.label];
        this.$emit('optionAdded', option);
        this.finish(option[0]);
      } catch (err) {
        this.error = err.response?.data?.error || this.i18n.t('general.error');
      } finally {
        this.saving = false;
      }
    },
    finish(id) {
      this.isOpen = false;
      this.query = '';
      if (id !== this.value) this.$emit('change', id);
      this.$emit('close');
    },
    onKey(e) {
      if (!this.isOpen) return;
      if (!['ArrowDown', 'ArrowUp', 'ArrowLeft', 'ArrowRight', 'Enter', 'Escape', 'Tab'].includes(e.key)) return;
      e.stopPropagation(); // AG Grid must not move the cell focus while typing
      if (e.key === 'Tab') { this.cancel(); return; }
      if (e.key === 'Escape') { e.preventDefault(); this.cancel(); return; }
      if (e.key === 'ArrowDown') { e.preventDefault(); this.focused = Math.min(this.rows.length - 1, this.focused + 1); return; }
      if (e.key === 'ArrowUp') { e.preventDefault(); this.focused = Math.max(0, this.focused - 1); return; }
      if (e.key === 'Enter') {
        e.preventDefault();
        const exact = exactOption(this.items, this.query);
        if (exact && this.rows[this.focused]?.kind !== 'option') { this.finish(exact[0]); return; }
        this.choose(this.rows[this.focused]);
      }
    }
  }
};
</script>
