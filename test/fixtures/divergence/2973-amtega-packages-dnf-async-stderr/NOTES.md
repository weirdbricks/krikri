# #2973 - amtega.mysql / amtega.packages async dnf stderr and locale

- Issue: https://github.com/weirdbricks/krikri/issues/2973
- Role: `amtega.mysql` (rocky), round round29957512, via its dependency
  `amtega.packages` 4.4.0
- Task: `amtega.packages : Setup operating system packages with dnf`
  (`roles/amtega.packages/tasks/packages_os_dnf.yml:3`), a looped
  `ansible.builtin.dnf` install with `async: "{{ packages_timeout }}"` /
  `poll: "{{ packages_poll }}"` and the role's `environment:` dict.

**What diverged.** The role's task environment pins `LANG`, `LC_ALL` and
`LANGUAGE` to `en_US.utf8`, a locale the Rocky target never generated. Real
ansible's `AnsibleModule._check_locale` replaces it with a usable locale
before the dnf module runs, so the dnf interpreter probe's stderr carries
only the `ModuleNotFoundError` tracebacks. Krikri's native dnf plugin had no
equivalent fallback, so libdnf's own `Failed to set locale, defaulting to
C.UTF-8` warning leaked onto the module process's stderr twice. The async
result also differed for a second reason: the remote async poll wrapper
folded the captured stderr into the result but left the wrapped base dict's
`stderr_lines: []` untouched, where real derives the lines from `stderr`.

**Fixture.** The role's looped async dnf task with `use_backend: dnf4` (this
Debian host's `pkg_mgr` fact is `apt`, so action-level backend detection
would fail before the module on both engines), an ungenerated locale
(`zz_ZZ.UTF-8`) in the task `environment:`, and a fake `dnf` python package
on `PYTHONPATH` that emits the locale warning only while `LC_ALL` is still
invalid. `no_log: true` hides the random async job id in the callback line
without censoring the registered result, which the debug task dumps.
`flags.txt` runs over ssh via the `fake-ssh` stub so the remote stderr
sidecar fold is exercised too. `expected.out` was captured from real
ansible-core 2.21.6 via `bin/krikri-capture-case`.

**Fix.** `PythonDnfProbe` now provides the `module_locale_fallback?` override
(shared by the dnf, yum, dnf5 and package plugins) and passes the resolved
task environment to its direct `Process.run` probe; `AsyncJobs.merge_module_stderr`
folds captured stderr and derives `stderr_lines` unless the result already
carries lines, and all three fold sites route through it.
