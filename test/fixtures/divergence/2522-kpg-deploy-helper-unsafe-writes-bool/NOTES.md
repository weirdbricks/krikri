# #2522 - deploy_helper's merged bool spec rejects a chaos `unsafe_writes`

- Issue: https://github.com/weirdbricks/krikri/issues/2522
- Playbook: krikri-playbook-generator `000025-multi-dpkg_divert-chaos.yml`
  ("Deploy_helper #25.1"), kpg class `deploy_helper: check mode, chaos`
  (`WrongType on t1:path`, `WrongType on t1:unsafe_writes`)
- Class: module output - the task fails on both engines; krikri did not fail
  at all

**What diverged.** In check mode, real ansible failed the task at module
setup with

```
[ERROR]: Task failed: Module failed: argument 'unsafe_writes' is of type str
and we were unable to convert to bool: The value 'tfgboe' is not a valid
boolean. Valid booleans include: ...
```

while krikri ran the module body and reported `changed: [localhost]` (plus
the `deploy_helper` fact). The chaos `path: 35` is NOT the trigger: `path` is
a path-typed option, so real coerces the int to `'35'` and never complains -
which is why this task only diverged on `unsafe_writes`.

**Why krikri had it wrong.** `unsafe_writes` is not one of
deploy_helper's own options: it arrives through `add_file_common_args=True`,
which merges `FILE_COMMON_ARGUMENTS` into the module spec with
`type='bool'`. `plugins/deploy_helper.cr`'s hand-rolled argspec pass listed
the key as supported (so it was not an unsupported-parameter error) but
never type-checked it, so the value reached `true?` and read as false.

**Fix.** The plugin now declares its bool options to the shared
`BasePlugin#validate_bool_params!` pass (`clean`, then the merged
`unsafe_writes`, in the merged spec's declaration order) instead of
hand-rolling the `clean` check, so an unconvertible value fails at module
setup exactly like real - and an explicit null reports the NoneType wording
the hand-rolled string check could not.

**Fixture.** The failing task is copied verbatim, with only what localhost
requires: `delegate_to: '{{ kpg_delegate }}'`/`delegate_facts:` dropped, and
the fixture hosts' group vars for `kpg_group`/`kpg_owner` plus the previous
task's register supplied as play vars so the module is reached instead of
failing on an undefined variable. The module never touches the filesystem:
the argspec check rejects `unsafe_writes` before the module body runs.
`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6 + community.general 12.5.0, in `--check`.
