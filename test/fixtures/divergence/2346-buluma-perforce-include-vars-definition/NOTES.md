# #2346 - buluma.perforce: a var used from an include_tasks statement

- Issue: https://github.com/weirdbricks/krikri/issues/2346
- Role: `buluma.perforce` (rocky, round `logs___1796423394`)
- Class: check-mode output gap (the finalization chain's fourth stanza)

## What diverged

The role's `rpm-key.yml` includes `export-key.yml` with the download directory
passed as an include-level variable:

```yaml
ansible.builtin.include_tasks: export-key.yml
vars:
  _perforce_key_dir: "{{ _perforce_rpm_key_dir.path }}"
```

In check mode the preceding `tempfile:` task skips, so its registered result is
the skip dict and `.path` misses. Real ansible-core 2.21.6 shortens the params
stanza to the bare prefix and appends a fourth stanza, the bare dict miss
Origin'd at the include statement's `vars:` value token:

```
<<< caused by >>>

Error while resolving value for 'dest'.
Origin: export-key.yml:16:11
...
<<< caused by >>>

object of type 'dict' has no attribute 'path'
Origin: rpm-key.yml:22:28
```

krikri collapsed the two levels into one stanza
(`Error while resolving value for 'dest': object of type 'dict' has no
attribute 'path'`, Origin at `export-key.yml:16:11`), 316 bytes short.

## Why

That fourth stanza comes from the var-definition scan in
`Executor#chain_value_failure_stanza`, which re-renders each var-layer value
reachable from the failing param and keeps the one that fails with exactly the
reported message. Two layers were missing from its view:

1. An `include_tasks:` statement's `vars:` reached the loaded tasks as VALUES
   only; their source positions were dropped (an `include_role:` statement
   already carries both). The scan therefore found no defining site for
   `_perforce_key_dir` and declined to emit the stanza.
2. The value bottoms out in a REGISTERED result, a host layer the scan never
   merged, so its re-render failed `'_perforce_rpm_key_dir' is undefined`
   instead of the dict miss the message names.

## What this case pins

The role's `rpm-key.yml` and `export-key.yml` byte for byte (their Origins are
line/column positions inside them), driven by the same looped
`include_tasks:` statement `redhat.yml` uses, with the one `_rpm_key` entry
from the role's `vars/redhat-9.yml`. It runs under `--check` (the round's own
mode, and the only mode where the `tempfile:` register is the skip dict): the
two error blocks - the get_url `dest:` one and the `always:` block's `file:
path:` one - and the recap.

`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
