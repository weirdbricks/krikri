# 2243 - geerlingguy.repo-dotdeb: a skipped loop child's two fact deprecations come out in the wrong order

- Issue: https://github.com/weirdbricks/krikri/issues/2243
- Role: `geerlingguy.repo-dotdeb` (ubuntu), round `logs___1796237008`
- Evidence: `logs___1796237008/geerlingguy_repo-dotdeb/compare_cold.diff` (block 8)

## What diverged

The role's `tasks/main.yml` puts three tasks inside a `block:` whose own
`when:` reads a gathered fact, so on a Debian > 8 host the block never runs:

```yaml
- block:
    - name: Install DotDeb repo.
      apt_repository:
        repo: "{{ item }}"
      with_items: "{{ dotdeb_sources }}"
      ...
  when: ansible_distribution_version | int < 9
```

The skip path prints two INJECT_FACTS_AS_VARS blocks for the looped child: one
for the fact read inside `defaults/main.yml`'s `dotdeb_sources` (which
`with_items` renders), one for the inherited `when:` clause. Real ansible
templates a task's loop source BEFORE the task's conditional -
`task_executor.py`'s `run()` calls `_get_loop_items()` first, and the
conditional is only evaluated inside `_run_loop()`/`_execute()` - so the
defaults read comes out FIRST and the block when:'s own second. krikri emitted
them the other way round (the inherited clause first), so the PLAY RECAP block
was byte-different with both warnings present.

The same ordering rule decides two neighbouring cases krikri also had wrong:
a loop that resolves to ZERO items never evaluates the conditional at all
(`run()` returns the "No items in the list" skip straight from
`_get_loop_items()`), so it must print no when: block, and the loop keyword's
own templating failure ("The `loop` value must resolve to a 'list'") fires
before the conditional too.

The fix makes the skipped-block printer resolve/render the child's loop source
first and emit the inherited clause's deprecation from inside that resolution
(see `print_skipped_looped_task`'s `on_conditional`).

## Case

`playbook.yml` runs the role; `roles/geerlingguy.repo-dotdeb/defaults/main.yml`
is the role's file verbatim, and `roles/geerlingguy.repo-dotdeb/tasks/main.yml`
is its block verbatim except for the three edits the in-process corpus needs
(each one explained in that file): the leading host-version-dependent debug
task is left out, the block's `when:` reads `ansible_os_family` instead of
`ansible_distribution_version | int < 9` (the role's clause is TRUE on the LMDE
capture box and FALSE on Ubuntu CI, and a TRUE verdict runs `apt_repository`),
and the looped child hides its per-item label with a constant
`loop_control.label` so the skipping lines do not pin the capture box's
distribution codename. Nothing here executes a module: every child is skipped,
which is exactly the round's shape. `expected.out` is
`bin/krikri-capture-case`'s capture from ansible-core 2.21.6.
