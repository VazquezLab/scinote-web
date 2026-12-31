<template>
  <!-- Hovering a value of an ontology-bound column shows its UBERON / CL ID as a link to the term's OBO PURL (fork, plan ontology-menus
       v4 section 4); lab terms say "lab term". Not shown while a menu is open or the button is pressed. -->
  <div ref="anchor" class="w-full" data-obt-curie-hover @mouseenter="enter" @mouseleave="leave" @mousedown="hide">
    <slot></slot>
    <teleport to="body" v-if="shown">
      <div ref="pop" class="obt-curie-popover fixed z-[1100] rounded border border-solid border-sn-light-grey bg-sn-white p-2 text-xs text-sn-black shadow-lg"
           :style="style" data-obt-curie-popover role="tooltip" @mouseenter="keep" @mouseleave="leave">
        <div v-for="term in terms" :key="`${term.label}|${term.curie}`" class="flex items-center gap-1.5 py-0.5">
          <span class="font-semibold">{{ term.label }}</span>
          <a v-if="term.curie" :href="purlFor(term.curie)" target="_blank" rel="noopener noreferrer"
             class="text-sn-blue underline" data-obt-curie-link>{{ term.curie }}</a>
          <span v-else class="text-sn-grey" data-obt-lab-term>{{ i18n.t('repositories.ontology.lab_term', { defaultValue: 'lab term' }) }}</span>
        </div>
      </div>
    </teleport>
  </div>
</template>

<script>
import { purlFor } from './list_menu_utils.js';

export default {
  name: 'CurieHover',
  props: {
    terms: { type: Array, default: () => [] } // [{ label, curie }]
  },
  data() {
    return { shown: false, style: {}, showTimer: null, hideTimer: null };
  },
  beforeUnmount() { clearTimeout(this.showTimer); clearTimeout(this.hideTimer); },
  methods: {
    purlFor,
    enter() {
      clearTimeout(this.hideTimer);
      if (this.terms.length === 0) return;
      this.showTimer = setTimeout(() => {
        if (document.querySelector('[data-obt-list-flyout]')) return; // a menu is open
        const r = this.$refs.anchor.getBoundingClientRect();
        const left = Math.min(Math.max(8, r.left), window.innerWidth - 280);
        this.style = { top: `${r.bottom + 4}px`, left: `${left}px` };
        this.shown = true;
      }, 350);
    },
    keep() { clearTimeout(this.hideTimer); },
    leave() {
      clearTimeout(this.showTimer);
      this.hideTimer = setTimeout(() => { this.shown = false; }, 200);
    },
    hide() { clearTimeout(this.showTimer); this.shown = false; }
  }
};
</script>
