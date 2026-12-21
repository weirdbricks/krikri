# Issue #3153: service action validation and `use:` dispatch

https://github.com/weirdbricks/krikri/issues/3153

Audit of `ansible.builtin.service` against ansible-core 2.21.6. The
service action plugin resolves `use:` to a builtin manager module
(`systemd`/`systemd_service`, `sysvinit`, `service`), falls back to the
generic `ansible.legacy.service` module for `openrc`, `upstart`, unknown
or empty values, preserves the module spelling in spec-error messages,
strips the systemd-unused params in pattern/runlevel/sleep/arguments/args
order, and crashes with a bare AttributeError on a native non-string
`use`. All tasks use nonexistent unit names so nothing on the host is
touched.
