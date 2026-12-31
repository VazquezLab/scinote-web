<template>
  <!-- fork (plan ontology-menus v4): per-row import warnings in amber (values matched by similarity, name/ID disagreements) -->
  <div v-if="warnings.length > 0" :title="warnings.join('\n')" class="flex items-center gap-2.5 text-sn-alert-brittlebush" data-obt-import-warning>
    <i class="sn-icon sn-icon-alert-warning"></i>
    <span class="truncate">{{ warnings.join(' · ') }}</span>
  </div>
</template>

<script>
export default {
  props: {
    params: { type: Object, required: true }
  },
  computed: {
    warnings() { return Array.isArray(this.params.data?.warnings) ? this.params.data.warnings : []; }
  }
};
</script>
