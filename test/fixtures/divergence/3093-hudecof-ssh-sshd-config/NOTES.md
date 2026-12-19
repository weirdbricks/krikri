# #3093 - hudecof.ssh's sshd_config.j2 fails on a second role-local filter

- Issue: https://github.com/weirdbricks/krikri/issues/3093
- Role: hudecof.ssh (with its meta dependency hudecof.filter_plugins)
- Class: behavioural bug (task failed where ansible rendered the template)

`hudecof.filter_plugins`'s `object_type.py` exports both `islist` and
`isnone`, and `sshd_config.j2` uses `value | islist` in a soft `{% if %}`
frame and `value | isnone` in the `{% elif %}` arm. krikri's render retry
registered only the one filter name the first unknown-filter error named,
so the retry reached `isnone` still unknown and failed the task with the
engine's bare `unknown filter "isnone"` wording. Ansible imports the whole
filter_plugins file when the loader first needs any name it exports.
