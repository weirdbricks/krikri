# #2410 - skriptfabrik.pacemaker: subscript key blamed its chain head

- Issue: https://github.com/weirdbricks/krikri/issues/2410
- Role: `skriptfabrik.pacemaker` 1.1.3 (ubuntu, round `round29942637`)
- Class: output gap (the failing task's [ERROR] chain)

## What diverged

The role ships no `pacemaker_cluster_group` default, while its
`vars/main.yml` declares

```yaml
pacemaker_primary_server: "{{ groups[pacemaker_cluster_group][0] }}"
```

so the task

```yaml
- name: Show primary node value
  ansible.builtin.debug:
    msg: "{{ pacemaker_primary_server }}"
```

fails while the subscript KEY renders. Real ansible-core 2.21.6 names that
key's own variable:

```
[ERROR]: Task failed: Finalization of task args for 'ansible.builtin.debug' failed: Error while resolving value for 'msg': 'pacemaker_cluster_group' is undefined
...
'pacemaker_cluster_group' is undefined
Origin: <WORK>/roles/skriptfabrik.pacemaker/vars/main.yml:6:27
```

krikri printed the same chain with the head blamed instead:

```
... Error while resolving value for 'msg': 'groups' is undefined
...
'groups' is undefined
```

`groups` resolved perfectly well; the miss was the key.

## Why

`Krikri.strict_undefined_message` names the failing chain's ROOT when no
other probe can pin the failure, and its bracket-key scan only looked for
dict-attribute MISSES inside a key, never for a key that is an unset name.
The lenient key resolution (`d[undef_idx ~ 'x']` rendering its key to "x")
could even invent a dict miss real ansible never reaches, because real
evaluates a bracket's key as its own strict sub-expression BEFORE the
subscript happens. The message builder now probes each top-level key's
operand pieces, in evaluation order, for an unset name - after the chain
prefix and every earlier key, so an undefined head or a miss on an earlier
key keeps its own wording (all four orderings live-verified vs
ansible-core 2.21.6).

The executor's var-definition scan also had to keep seeing the origin link:
it re-renders a candidate definition strictly and compares the message, and
it only injected the `groups` magic var for dict-miss messages, so with the
new wording it would have blamed `groups` again and dropped the
`vars/main.yml:6:27` link real prints.

## What this case pins

The role's `tasks/main.yml`, `tasks/cluster/determine_primary_node.yml` and
`vars/main.yml` verbatim, run through a play that invokes the role. The
failing task is the role's first import, so nothing needing a real host runs
before it; `pcs` is simply absent (rc 127, `failed_when: false`), which skips
the block ahead of it. `expected.out` was captured with
`bin/krikri-capture-case` from real ansible-core 2.21.6.
