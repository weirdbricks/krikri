# Issue #3153: service `use: sysvinit` dispatch

https://github.com/weirdbricks/krikri/issues/3153

Audit of `ansible.builtin.service` against ansible-core 2.21.6. The
service action plugin dispatches `use: sysvinit` to the
ansible.legacy.sysvinit module, which:

- accepts a path-valued `name` verbatim (not just `/etc/init.d/<name>`);
- runs the init script itself for state changes (with `arguments:`
  appended) while `pattern:` replaces the status probe;
- reports the `enabled` status entry with `runlevels` and check-mode
  nulls/null shape, and the raw state string (or Python None -> "null")
  as the other status key;
- warns when both `arguments` and its alias `args` are set, and when a
  `pattern:` finds nothing in ps output;
- fails a missing script with the module's trailing `": "` message.

`fake-init` is a harmless script inside the scratch tree; every task only
runs it or uses check mode, so no host service is touched.
