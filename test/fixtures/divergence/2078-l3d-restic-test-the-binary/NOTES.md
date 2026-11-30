# #2078 - l3d.restic: "(INSTALL) Test the binary" ok where ansible failed

- Issue: https://github.com/weirdbricks/krikri/issues/2078
- Role: `l3d.restic` (ubuntu host, round `logs___1796026179`, round29933839)
- Class: behavioural bug (ansible task fatal + `ignored=1`, krikri task ok +
  `ignored=0`)

**What diverged.** The role's `(INSTALL) Decompress the binary` task is a
`shell:` with a `creates:` guard:

```yaml
ansible.builtin.shell: "bzip2 -dc {{ get_url_restic.dest }} > {{ restic_bin_bath }}"
args:
  creates: '{{ restic_download_path }}/bin/restic-{{ restic_version }}'
```

`bzip2` is not installed on the round host, so in the cold run the shell's
`> file` redirect still created a **zero-byte** `restic-0.15.1` before the
shell exited 127, and the `creates:` guard then skipped re-decompressing it on
every later run. The warm run's `(INSTALL) Test the binary` therefore executed
an empty file:

- real ansible: `command:` runs the argv through `Popen` with
  `shell=False`, so `execve()` returns ENOEXEC and the module fails with
  `rc: 8`, `msg: "Error executing command."` and the exception text
  `[Errno 8] Exec format error: b'...'` - which `ignore_errors: true` turns
  into the fatal-but-ignored task (`ignored=1`) the role's own
  "Remove faulty binary"/"Fail if restic could not be installed" tasks are
  written to react to.
- krikri: `Process.new` goes through `execvpe`, and glibc's legacy
  compatibility fallback re-runs an ENOEXEC file through `/bin/sh`. An empty
  script exits 0, so the task reported `ok: [testhost]` with `rc: 0` and the
  role's failure handling never fired.

**Fixture.** The role's three tasks verbatim (`(INSTALL) Test the binary`,
`(INSTALL) Remove faulty binary`, `(INSTALL) Fail if restic could not be
installed`), with `restic_bin_bath` pointed into the case's own scratch tree
and two corpus-only setup tasks reproducing the warm round's state: the
download directory and the zero-byte binary. Everything stays inside the
case tree.

**Fix.** `RunCommandFailure.executable_format?` answers the execve verdict the
kernel would give (a `#!` script, or an ELF matching this host's class and
machine), and `CommandPlugin#exec_format_failure` turns the negative answer
into ansible's ENOEXEC result (`rc: 8`, the `[Errno 8] Exec format error:
b'...'` exception) before `Process.new` can fall back to `/bin/sh`.
`RunCommandFailure.exec_check` uses the same predicate, so `gem`/`npm`/`pip`/
`dnf5` report ENOEXEC too instead of silently running the "script".
