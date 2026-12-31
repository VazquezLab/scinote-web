<template>
  <!-- Nested rows (add-on nested_rows.rb): a lot's cell line(s); one line = link to it. -->
  <div class="truncate" :title="value.names || ''">
    <a v-if="value.url" :href="value.url" class="text-sn-blue hover:no-underline" data-e2e="obt-nested-parent">{{ value.names }}</a>
    <span v-else-if="value.names" data-e2e="obt-nested-parent">{{ value.names }}</span>
  </div>
</template>

<script>
export default {
  name: 'NestedRowsParentRenderer',
  props: {
    params: { required: true }
  },
  computed: {
    value() {
      return this.params.data?.obt_parent_line || {};
    }
  }
};
</script>
