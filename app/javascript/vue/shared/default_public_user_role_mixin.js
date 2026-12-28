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
  computed: {
    // ticked but the roles have not arrived yet: Create waits, so a fast click cannot make a private record
    accessReady() {
      return !this.visible || this.defaultRole !== null;
    }
  },
  data() {
    return {
      // lab rule: everything is open to everyone in the lab (owner 2026-12-28: records private to their creator were bugs)
      visible: true,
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
