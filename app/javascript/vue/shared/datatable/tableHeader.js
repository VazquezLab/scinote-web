export default {
  template: `
    <div class="w-full grid items-center group gap-2"
         :class="{'cursor-pointer': params.enableSorting, 'grid-cols-[minmax(0,1fr)_1.5rem]': params.wrapHeader, 'grid-cols-[auto_1.5rem]': !params.wrapHeader}"
         :data-e2e="'e2e-CO-tableHeader-' + params.column.colId "
         @click="onSortRequested((activeSort == 'asc' ? 'desc' : 'asc'), $event)">
      <div v-if="params.html" class="customHeaderLabel truncate" v-html="params.html" :title="hoverText"></div>
      <div v-else-if="params.wrapHeader" :title="hoverText"
           class="customHeaderLabel obt-header-wrap min-w-0 whitespace-normal [overflow-wrap:normal] [word-break:normal] leading-tight py-1">
        <!-- breaks only at spaces and after underscores (never inside a word); the "i" flows at the end of the text -->
        <span v-html="wrappedLabel"></span><button v-if="description" type="button" ref="infoButton"
                class="obt-header-info inline-block align-middle ml-1 border-0 bg-transparent p-0 leading-none text-sn-grey hover:text-sn-blue focus:text-sn-blue"
                :aria-label="infoLabel" :aria-expanded="infoOpen ? 'true' : 'false'" :aria-describedby="infoOpen ? infoId : null"
                data-e2e="e2e-BT-tableHeader-info"
                @click.stop="toggleInfo" @keydown.enter.stop.prevent="toggleInfo" @keydown.space.stop.prevent="toggleInfo"
                @keydown.esc.stop="infoOpen = false"><i class="sn-icon sn-icon-info text-xs"></i></button>
        <teleport to="body">
          <div v-if="infoOpen" :id="infoId" ref="infoPopover" role="tooltip" class="obt-header-popover z-[1100] max-w-[320px] rounded border border-sn-light-grey bg-sn-white p-3 text-sm text-sn-black shadow-lg whitespace-normal"
               :style="popoverStyle" data-e2e="e2e-TX-tableHeader-description">
            <div class="font-bold mb-1">{{ params.displayName }}</div>
            <div v-html="descriptionHtml"></div>
          </div>
        </teleport>
      </div>
      <div v-else class="customHeaderLabel truncate">{{ params.displayName }}</div>
      <div v-if="activeSort == 'asc'" class="customSortDownLabel text-sn-black" data-e2e="e2e-BT-tableHeader-sortedAsc">
        <i class="sn-icon sn-icon-sort-up"></i>
      </div>
      <div v-if="activeSort == 'desc'" class="customSortUpLabel text-sn-black" data-e2e="e2e-BT-tableHeader-sortedDesc">
        <i class="sn-icon sn-icon-sort-down"></i>
      </div>
      <div v-if="activeSort == null && params.enableSorting" class="text-sn-black tw-hidden group-hover:block" data-e2e="e2e-BT-tableHeader-sortUpDown">
        <i class="sn-icon sn-icon-sort"></i>
      </div>
    </div>
  `,
  data() {
    return {
      activeSort: null,
      infoOpen: false,
      popoverStyle: {},
      infoId: `obt-header-desc-${Math.random().toString(36).slice(2, 10)}`
    };
  },
  computed: {
    description() {
      return (this.params.description || '').trim();
    },
    // Full name, with the description when there is one (native hover text; the "i" button gives the same to keyboard and touch).
    // A native tooltip cannot hold links: [name](https://…) is shown as "name (https://…)".
    hoverText() {
      if (!this.description) return this.params.displayName;
      const plain = this.description.replace(/\[([^\]]+)\]\((https:\/\/[^\s)]+)\)/g, '$1 ($2)');
      return `${this.params.displayName} — ${plain}`;
    },
    // Popover text: everything escaped, then [name](https://…) links (https only) made clickable, opening in a new tab.
    descriptionHtml() {
      const escaped = this.description.replace(/[&<>"']/g, (c) => ({
        '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'
      }[c]));
      return escaped.replace(/\[([^\]]+)\]\((https:\/\/[^\s)]+)\)/g,
        '<a href="$2" target="_blank" rel="noopener noreferrer" class="text-sn-blue underline">$1</a>');
    },
    // Escaped name with a line-break opportunity after each underscore (rendered label only; the column name itself is unchanged).
    wrappedLabel() {
      const escaped = String(this.params.displayName || '').replace(/[&<>"']/g, (c) => ({
        '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'
      }[c]));
      return escaped.replace(/_/g, '_<wbr>');
    },
    infoLabel() {
      return `${this.params.infoButtonLabel || 'About this column'}: ${this.params.displayName}`;
    }
  },
  beforeMount() {},
  mounted() {
    this.params.column.addEventListener('sortChanged', this.onSortChanged);
    this.onSortChanged();
    document.addEventListener('click', this.closeInfo, true);
  },
  beforeUnmount() {
    document.removeEventListener('click', this.closeInfo, true);
  },
  methods: {
    toggleInfo() {
      this.infoOpen = !this.infoOpen;
      if (!this.infoOpen) return;

      const rect = this.$refs.infoButton.getBoundingClientRect();
      const left = Math.min(Math.max(8, rect.left), window.innerWidth - 328);
      this.popoverStyle = { position: 'fixed', top: `${rect.bottom + 6}px`, left: `${left}px` };
    },
    closeInfo(event) {
      if (!this.infoOpen) return;
      if (this.$refs.infoButton && this.$refs.infoButton.contains(event.target)) return;
      if (this.$refs.infoPopover && this.$refs.infoPopover.contains(event.target)) return; // e.g. following a link in it

      this.infoOpen = false;
    },
    onSortChanged() {
      this.activeSort = null;
      if (this.params.column.isSortAscending()) {
        this.activeSort = 'asc';
      } else if (this.params.column.isSortDescending()) {
        this.activeSort = 'desc';
      }
    },

    onSortRequested(order, event) {
      if (!this.params.enableSorting) return;
      if (event.target.closest && event.target.closest('.obt-header-info')) return;

      this.params.setSort(order, event.shiftKey);
    }
  }
};
