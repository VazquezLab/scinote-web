import axios from '../../packs/custom_axios.js';

export default {
  watch: {
    visible(newValue) {
      if (newValue) {
        // the lab's rule: everyone in the lab can work in what is shared with all members (owner decision 2026-12-27)
        const role = this.userRoles.find((r) => r[1] === 'User') || this.userRoles.find((r) => r[1] === 'Viewer');
        this.defaultRole = role ? role[0] : null;
      } else {
        this.defaultRole = null;
      }
    }
  },
  mounted() {
    this.fetchUserRoles();
  },
  data() {
    return {
      visible: false,
      defaultRole: null,
      userRoles: [],
    }
  },
  methods: {
    changeRole(role) {
      this.defaultRole = role;
    },
    fetchUserRoles() {
      axios.get(this.userRolesUrl())
        .then((response) => {
          this.userRoles = response.data.data;
        });
    },
  }
};
