# 3386 - assemble audit parity fixes

- Issue: https://github.com/weirdbricks/krikri/issues/3386
- Class: behavioral parity bugs found during the plugins/assemble.cr
  code-quality audit.

## What diverged

- **Delegated falsy non-string delimiter**: with `remote_src: false` and a
  falsy YAML literal `delimiter: false`, real's action plugin truthiness test
  skips the delimiter; krikri inserted its Python str (`False`) between
  fragments.
- **Module path expansion**: assemble.py's path-typed `src:`/`dest:` expand
  `$VARS` then `~` through `check_type_path`; krikri used the raw strings
  (and the delegated executor dropped the resolved local `src:` path).
- **validate: %-format errors**: krikri used a private drifted formatter that
  reported `not enough arguments for format string` for `true %c %s`; real
  reports Python's first conversion error (`%c requires int or char`).
- **Existing symlink dest**: `AnsibleModule.atomic_move` stages a temp and
  renames it over `dest`, replacing a symlink; krikri wrote through the
  symlink and modified its target.
- **Refused chmod**: `basic.py`'s `set_mode_if_different` crashes the module
  on a non-symlink chmod `OSError`; krikri swallowed every `File::Error`.

## How the case covers them

The playbook builds fragments in scratch, exercises the delegated falsy
delimiter and reads the content back, runs module-path `$VAR`/`~` expansion,
runs delegated `~` src with `$VAR` dest, fails a `%c` validate, replaces a
symlink dest and prints `islnk` plus the new content, and attempts a
`mode: "0600"` assemble onto procfs `/proc/sys/kernel/ostype` (root-owned
mode 0444, content `Linux\n`), whose chmod fails EPERM for a non-root run.

`PYTHONWARNINGS=ignore` in `env.txt` suppresses this capture host's
cryptography DSA-deprecation warning (a host library artifact, like the
other cases pinned with it).
