# #2165 - a skipped task whose `no_log:` renders to `omit` loses its result line

- Issue: https://github.com/weirdbricks/krikri/issues/2165
- Role: ontic.awscli 2.4.0 (rocky), round round29935747
- Class: output text - both engines skip the task, krikri printed the
  skipping lines and real printed none

**What diverged.** The role's `tasks/configure.yml` configures `~/.aws` with a
`file:` and two `template:` tasks, each looped over
`with_items: '{{ awscli_users }}'` and guarded by
`when: 'awscli_users | default(None) != None'`. `defaults/main.yml` sets
`awscli_users:` to null, so there is one `None` item and the condition is
false. Real printed the task banner and no result line at all, while krikri
printed:

```
skipping: [testhost] => (item=None)
skipping: [testhost]
```

and real also printed two `[WARNING]: Callback dispatch ...` blocks that krikri
had no equivalent for.

**Why real prints nothing.** A `when:`-false skip is recorded BEFORE ansible
post-validates the task's keywords, so `Task.update_result_no_log`
(ansible-core 2.21.6, `playbook/base.py`) stores its internal `Sentinel` class
- the `omit` sentinel - in the result's `no_log` field instead of a bool.
Exporting that result for the callback then raises `Type 'type' is unsupported
for variable storage` (`_internal/_json/__init__.py`), and
`TaskQueueManager.send_callback` reports the failed dispatch in place of the
line. The banner and the recap counters are unaffected; the task's own
deprecations are lost with it, because the callback drops the result before
`_handle_warnings`. krikri now suppresses those lines and prints real's own
dispatch-failure block (deduplicated by full text, one per dispatch name),
which is what this recording pins.

**Why this case has one block, not two.** `extract-repro` lifted the task
verbatim, and the extracted play defines no `awscli_users`, so the loop source
is UNDEFINED: real evaluates the false `when:` first and never templates the
loop, leaving only the task-level skip dispatch. The round's own shape (null
list, one `None` item, an item dispatch plus the task-level one) is pinned by
`test/integration/skipped_no_log_loop_item_label_test.cr`'s "drops both the
item and aggregate lines" case, live-verified against the same ansible-core.

**Recording.** `expected.out` is a `bin/krikri-capture-case` transcript of real
ansible-core 2.21.6, re-captured after the fix to confirm the recording had not
drifted from a fresh run. `inventory.ini` pins the interpreter on the `[local]`
host, and `roles/ontic.awscli/` is the role tree the round ran.
