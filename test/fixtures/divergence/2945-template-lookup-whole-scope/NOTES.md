# #2945 - a template that calls lookup() re-renders the whole variable scope

- Issue: https://github.com/weirdbricks/krikri/issues/2945
- Class: behavioural - a task fails on krikri that succeeds on ansible, and a
  controller-side lookup held by an unrelated variable runs.

## What diverged

Role `a` holds `a_unused: "{{ lookup('file', '/nonexistent-krikri-audit-2945') }}"`
in its `vars/main.yml`, and role `b` renders a template whose whole body is
`lookup("ansible.builtin.vars", "b_value", default=false)` - the shape
amtega.epel's `epel.fact.j2` uses. Real ansible never reads `a_unused`, so its
lookup never runs and the play reports `ok=2`.

krikri failed the template task with

```
Failed to render template: The lookup plugin 'file' failed: Unable to access the file '/nonexistent-krikri-audit-2945': File not found.
```

The `lookup` name in the template's AST widened the eager scope preparation
back to every stored variable (`FULL_SCOPE_NAMES`), so role `a`'s unrelated
lookup ran while rendering role `b`'s file. With a `pipe` lookup in that
variable instead, krikri wrote its side-effect file and real did not.

## Why

Real ansible-core templates a variable only where a template reads it. A
`lookup('vars', name)` reaches a stored name by STRING, but the name it reads
is templated at that read, not before the render. krikri now leaves those
names out of the prepared scope and resolves one lazily when a lookup (or any
other reader) actually asks for it, so `lookup`/`query` no longer forces the
whole scope - only the `vars` dict itself still does, since it is one plain
JSON snapshot.

## Fixture

The issue's own repro, verbatim (the roles and the playbook), with the
template's dest pointed at `{{ playbook_dir }}/out.txt` so the replay can
normalize it. `expected.out` was captured with `bin/krikri-capture-case` from
real ansible-core 2.21.6.
