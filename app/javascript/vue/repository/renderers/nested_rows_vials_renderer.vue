<template>
  <!-- Nested rows (add-on nested_rows.rb): a cell line's total vials, with the arrow that shows its lots underneath. -->
  <div class="flex items-center gap-1 h-full">
    <button type="button"
            class="btn btn-light icon-btn btn-xs shrink-0"
            :aria-expanded="open ? 'true' : 'false'"
            :aria-label="open ? i18n.t('obt_nested_rows.hide_lots') : i18n.t('obt_nested_rows.show_lots')"
            :title="open ? i18n.t('obt_nested_rows.hide_lots') : i18n.t('obt_nested_rows.show_lots')"
            data-e2e="obt-nested-toggle"
            @click.stop="toggle">
      <i class="sn-icon" :class="open ? 'sn-icon-down' : 'sn-icon-right'"></i>
    </button>
    <span data-e2e="obt-nested-vials">{{ i18n.t('obt_nested_rows.vials_count', { count: total.vials ?? 0 }) }}</span>
    <span v-if="total.pooled > 0" class="text-sn-grey-700 text-xs whitespace-nowrap" data-e2e="obt-nested-pooled">
      {{ i18n.t('obt_nested_rows.pooled', { count: total.pooled }) }}
    </span>
    <span v-if="total.uncounted > 0" class="text-sn-grey-700 text-xs whitespace-nowrap">
      {{ i18n.t('obt_nested_rows.uncounted', { count: total.uncounted }) }}
    </span>
  </div>
</template>

<script>
export const DETAIL_PREFIX = 'obt-detail-';

export default {
  name: 'NestedRowsVialsRenderer',
  props: {
    params: { required: true }
  },
  data() {
    return { open: false };
  },
  computed: {
    total() {
      return this.params.data?.obt_vials || {};
    },
    detailId() {
      return `${DETAIL_PREFIX}${this.params.data?.id}`;
    }
  },
  mounted() {
    this.syncOpen();
  },
  methods: {
    // The detail row may disappear (page change, reload): read the state from the grid, not from memory.
    syncOpen() {
      this.open = !!this.params.api?.getRowNode(`e2e-TB-row-${this.detailId}`);
    },
    // Rebuilt on refresh (AG Grid creates a new renderer), which re-reads the open state from the grid.
    refresh() {
      return false;
    },
    toggle() {
      const { api, node } = this.params;
      const existing = api.getRowNode(`e2e-TB-row-${this.detailId}`);
      if (existing) {
        api.applyTransaction({ remove: [existing.data] });
      } else {
        api.applyTransaction({
          add: [{
            id: this.detailId,
            code: this.detailId,
            __obtDetail: true,
            lineId: this.params.data.id,
            repositoryId: this.params.data.repository_id
          }],
          addIndex: node.rowIndex + 1
        });
      }
      this.syncOpen();
    }
  }
};
</script>
