# #2394 - a dotted `is defined` over a var whose own template cannot materialize

- Issue: https://github.com/weirdbricks/krikri/issues/2394
- Role: `ansibleguy.linux_users` (rocky host, round `logs___1796535595`,
  round29942280)
- Class: behavioural bug - exit code differs: ansible=0 (6 skips),
  krikri=2 (fatal on the first task)

**What diverged.** The role's `defaults/main.yml` builds its auth table
from another variable nothing sets:

```yaml
SYS_AUTH: "{{ defaults_sa | combine(system_auth, recursive=true) }}"
```

and `tasks/main.yml` gates both imports on members of it:

```yaml
- name: User/Group | Processing groups
  ansible.builtin.import_tasks: group.yml
  when:
    - SYS_AUTH.groups is defined
    - SYS_AUTH.groups|length > 0
```

`SYS_AUTH.groups` has no value to read a `groups` member off, so real
answers the test undefined and skips. krikri answered *defined* and ran the
task, whose next clause (`SYS_AUTH.groups|length > 0`) then failed the play
with `'system_auth' is undefined`.

**Why krikri said defined.** The dotted definedness probe resolves the
operand through `VariableLookup`, which re-renders the base variable's own
stored template leniently. The lenient render drops the failing
`combine(system_auth, ...)` argument, so `SYS_AUTH` still renders to a good
defaults dict and `.groups` still hits. Real never gets that far: ansible
defers the whole reference onto the base's value, and a base that cannot
materialize leaves the test undefined. The bare-name form
(`SYS_AUTH is defined`) already answered false through
`VarSubstitutor#unresolvable_template?`; the dotted form never asked.

**Second half: the include skip lines.** With the conditional fixed, blocks
5-9 of the transcript still differed: the role's looped
`include_tasks:` in `tasks/debian/group.yml` sit under the same skipped
import and loop over `{{ user_groups }}`, which the skipped `set_fact:` never
set. Real evaluates the loop source, saves that undefined error, then
honours the false inherited conditional and prints one bare
`skipping: [host]`; krikri printed
`skipping: [host] => (item=(censored due to no_log))` for each, because its
include skip branch asked the no_log censoring helper before knowing whether
there is an item at all. Only a per-item skip carries `(item=...)`.

**Fix.** `ConditionalEvaluator.defined?` asks the operand's base variable
first (a dotted access can only be defined if what it starts from is), and
the include skip branches (`run_include_tasks_once`,
`run_include_role_once`) only build an `(item=...)` label for a per-item
iteration.

`expected.out` is captured with `bin/krikri-capture-case` from pinned
ansible-core 2.21.6 over the role's own `tasks/` + `defaults/`; the play is
the round's `site.yml` adapted to localhost (`become` dropped - every task
skips, so nothing needs root).
