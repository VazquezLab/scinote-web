<template>
  <!-- Nested rows (add-on nested_rows.rb): the lots of one cell line, shown under its row. Read-only; never selectable. -->
  <div class="obt-nested-detail pl-14 pr-4 py-2 bg-sn-super-light-grey h-full overflow-auto" data-e2e="obt-nested-detail" @click.stop>
    <div v-if="state === 'loading'" class="text-sn-grey-700 text-sm py-2">{{ i18n.t('obt_nested_rows.loading') }}</div>
    <div v-else-if="state === 'error'" class="text-sn-delete-red text-sm py-2">{{ i18n.t('obt_nested_rows.load_error') }}</div>
    <div v-else-if="lots.length === 0" class="text-sn-grey-700 text-sm py-2">{{ i18n.t('obt_nested_rows.no_lots') }}</div>
    <table v-else class="w-full table-auto text-sm leading-5">
      <thead>
        <tr class="text-left text-sn-grey-700">
          <th class="font-semibold py-1 pr-3">{{ i18n.t('obt_nested_rows.lot') }}</th>
          <th class="font-semibold py-1 pr-3">{{ i18n.t('obt_nested_rows.passage') }}</th>
          <th class="font-semibold py-1 pr-3">{{ i18n.t('obt_nested_rows.freeze_date') }}</th>
          <th class="font-semibold py-1 pr-3">{{ i18n.t('obt_nested_rows.owner') }}</th>
          <th class="font-semibold py-1 pr-3">{{ i18n.t('obt_nested_rows.myco') }}</th>
          <th class="font-semibold py-1 pr-3">{{ i18n.t('obt_nested_rows.status') }}</th>
          <th class="font-semibold py-1 pr-3">{{ i18n.t('obt_nested_rows.vials') }}</th>
          <th class="font-semibold py-1">{{ i18n.t('obt_nested_rows.locations') }}</th>
        </tr>
      </thead>
      <tbody>
        <tr v-for="lot in lots" :key="lot.id" class="border-t border-sn-light-grey align-top" :class="{ 'text-sn-grey-500': isClosed(lot) }"
            data-e2e="obt-nested-lot">
          <td class="py-1 pr-6 whitespace-nowrap">
            <a :href="lot.url" class="text-sn-blue hover:no-underline" @click.prevent="openCard(lot)">{{ lot.name }}</a>
            <span v-if="lot.pooled" class="ml-2 inline-block px-1 rounded bg-sn-light-grey text-xs whitespace-nowrap" data-e2e="obt-nested-pooled-badge">
              {{ i18n.t('obt_nested_rows.pooled_badge') }}
            </span>
          </td>
          <td class="py-1 pr-3">{{ lot.passage }}</td>
          <td class="py-1 pr-3">{{ lot.freeze_date || '' }}</td>
          <td class="py-1 pr-3">{{ lot.owner }}</td>
          <td class="py-1 pr-3">{{ lot.myco || '' }}</td>
          <td class="py-1 pr-3">{{ lot.state || '' }}</td>
          <td class="py-1 pr-3" data-e2e="obt-nested-lot-vials">{{ lot.vials ?? lot.note ?? '' }}</td>
          <td class="py-1">{{ (lot.slots || []).join('; ') }}</td>
        </tr>
      </tbody>
    </table>
  </div>
</template>

<script>
import axios from '../../../packs/custom_axios.js';

const ROW = 30;

export default {
  name: 'NestedRowsDetail',
  props: {
    params: { required: true }
  },
  data() {
    return { state: 'loading', lots: [] };
  },
  mounted() {
    this.load();
  },
  methods: {
    load() {
      axios.get('/obt/vials', { params: { id: this.params.data.lineId, nested: '1' } })
        .then((response) => {
          this.lots = response.data?.lots || [];
          this.state = 'ready';
          this.resize();
        })
        .catch(() => {
          this.state = 'error';
          this.resize();
        });
    },
    resize() {
      this.$nextTick(() => {
        const height = this.lots.length ? 16 + ROW * (this.lots.length + 1) : 44;
        this.params.node.setRowHeight(Math.min(height, 420));
        this.params.api.onRowHeightChanged();
      });
    },
    isClosed(lot) {
      return /^(closed|used up)$/i.test(lot.state || '') || lot.vials === 0;
    },
    openCard(lot) {
      if (window.repositoryItemSidebarComponent) {
        window.repositoryItemSidebarComponent.toggleShowHideSidebar(lot.url);
      } else {
        window.location.href = lot.url;
      }
    },
    refresh() {
      return false;
    }
  }
};
</script>
