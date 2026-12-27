import axios from '../../packs/custom_axios.js';

export default {
  watch: {
    visible(newValue) {
      this.defaultRole = newValue ? this.preferredRole() : null;
    },
    // ticked before the roles arrived: take the default once they do (unless a role was chosen meanwhile)
    userRoles() {
      if (this.visible && this.defaultRole === null) this.defaultRole = this.preferredRole();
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
    // the lab's rule: everyone in the lab can work in what is shared with all members (owner decision 2026-12-27)
    preferredRole() {
      const role = this.userRoles.find((r) => r[1] === 'User') || this.userRoles.find((r) => r[1] === 'Viewer');
      return role ? role[0] : null;
    },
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
