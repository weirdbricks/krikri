# Issue #2513 - exphost.download: an unnamed task's chain pointed at a named sibling

- Issue: https://github.com/weirdbricks/krikri/issues/2513
- Role: `exphost.download` (round round29948763, rocky)
- Class: `[ERROR]` chain Origin - wrong task line, and one extra level

## What diverged

The role's second task is unnamed (`- debug:` with an undefined
`msg: "{{ downloads }}"`), and its first task is `- name: debug`.

Real ansible prints the two-level chain an unnamed task gets, Origin'd at
the FAILING task's module key (`main.yml:5:3`):

```
Task failed: Finalization of task args for 'ansible.builtin.debug' failed.
Origin: <WORK>/roles/exphost.download/tasks/main.yml:5:3
...
<<< caused by >>>

Error while resolving value for 'msg': 'downloads' is undefined
Origin: .../main.yml:6:10
```

krikri printed the three-level block a NAMED task gets, pointing at the
first task's `name` key (`main.yml:2:3`) and at its `debug:`/`msg:` lines:

```
Task failed.
Origin: <WORK>/roles/exphost.download/tasks/main.yml:2:3
...
<<< caused by >>>

Finalization of task args for 'ansible.builtin.debug' failed.
Origin: .../main.yml:3:3
...
<<< caused by >>>

Error while resolving value for 'msg': 'downloads' is undefined
Origin: .../main.yml:4:10
```

## Why

The parser names an unnamed task after its action
(`Task.new(name || as_written_module_name, module_name)`), so this task's
synthesized name is `debug` - exactly the first task's written name. The
chain builder scans the task's source file for a `- name:` line whose text
equals the task's name, and its source-line preference found no match (the
unnamed task has no name line), so its first-match fallback returned the
sibling's line. Real ansible never Origins an unnamed task at a `name` key
it does not have: the task level collapses into the module level.

The locator now only scans when the task carries an explicit name.

## Case

`playbook.yml` is the role's `tasks/main.yml` verbatim on localhost
(`inventory.ini` pins the interpreter); the unnamed task fails during
argument finalization, so the case needs nothing from a host.
`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
