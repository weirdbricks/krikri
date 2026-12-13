# #2166 - the same broken apt configuration, in CHECK mode

- Issue: https://github.com/weirdbricks/krikri/issues/2166
- Role: claranet.apt 1.1.0 (ubuntu), round round29935706
- Class: check-mode output text - the task fails on both engines, with a
  different message and a different result dict

**What diverged.** The round ran the role's check phase after its cold run, so
`/etc/apt/apt.conf.d/99ansible` - the malformed part the role's own template
renders - was already on the host (issue #2163's file: a quoted
`Unattended-Upgrade::Origins-Pattern` value with the YAML list's double quotes
still inside it). Real ansible reported the module's own import crash for every
loop item:

```
[ERROR]: Task failed: Module failed: E:Syntax error /etc/apt/apt.conf.d/99ansible:21: Extra junk after value
failed: [testhost] (item=python3-apt) => {"ansible_loop_var": "item", "changed": false, "item": "python3-apt", "msg": "Task failed: Module failed: E:Syntax error ..."}
```

while krikri printed its check-mode refusal instead, for every item:
"python3-apt must be installed to use check mode. If run normally this module
can auto-install it, see the auto_install_module_deps option."

**Why krikri had it wrong.** Same root cause as #2163: the `python3 -c 'import
apt'` probe saw `apt_pkg.Error` (raised from `apt_pkg.init_config()` while
python-apt parsed the broken part) and answered only "bindings absent".
Check mode is where that answer is loudest and most wrong - apt.py's
`!HAVE_PYTHON_APT` ladder fails the task with the missing-python3-apt message
when it is in check mode, and that ladder runs *after* the module-level
`import apt`, which never completes on such a host.

**Fix.** No new engine change: #2163's fix already classifies the probe
(`AptLockRetry#apt_python_apt_import` reports `crash` apart from `present`) and
puts that crash check first in `plugins/apt.cr#execute_inner`, ahead of the
`@check_mode && !python_apt[:present]` refusal - so a check-mode task now
reports the import crash like real does. This case pins the check-mode half,
which #2163's normal-run case does not cover (the refusal gate is a separate
branch); krikri 0.9.3339, the round's build, fails it with the refusal text.

**Fixture.** The round's failing task is copied verbatim (`pkg: "{{ item }}"`,
the role's own `_apt_required_packages` loop var, `cache_valid_time`), pointed
at localhost. The malformed part is committed beside the playbook as
`99ansible` and handed to both engines through the task's own `environment:
APT_CONFIG=` - it is not written by a task, because a `--check` run must not
write anything (on the round's host the file was left over from the cold run),
and a corpus case may not write `/etc/apt/apt.conf.d`. python-apt parses that
file while importing, so every loop item dies before any package operation and
no host state is touched. `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6.
