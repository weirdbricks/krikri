# #2191 - a `default(...)` argument is only evaluated when its source is undefined

- Issue: https://github.com/weirdbricks/krikri/issues/2191
- Role: `buluma.sudo` v26.11.0 (ubuntu), round `logs___1796178003`,
  class `install-sudo-packages-package|cold|changed`
- Class: behavioural - exit code differs. Real: `ok` (rc=0, `ok=6 failed=0`).
  krikri: `fatal` (rc=2, `ok=5 failed=1`).

**What diverged.** The role's "Install sudo packages (package)" task,
verbatim:

```yaml
    - name: Install sudo packages (package)
      ansible.builtin.package:
        name: "{{ item }}"
        state: present
      loop: "{{ sudo_facts_packages.split() }}"
```

Real printed `ok: [testhost] => (item=sudo)`; krikri printed

```
[ERROR]: Task failed: 'sudo_facts_packages' is undefined
```

then, once the loop stopped swallowing it, the real cause:

```
'sudo_distribution' is undefined
```

**Why krikri had it wrong.** `sudo_facts_packages` comes from the role's
`vars/main.yml`, a `>-` scalar starting with

```
{% set _dist = ansible_facts['distribution'] | default(sudo_distribution) %}
```

`sudo_distribution` is set only by the role's own `gather_facts.yml`
fallback, which runs from the `rescue:` of the connection-test block - so on
a host whose `wait_for_connection` succeeds the name never exists. That is
harmless because Jinja2 (and so Ansible) evaluates a `default()` filter's
ARGUMENT only when the filter's own source is undefined; a missing name is
an `Undefined` object that fails on USE, not on lookup. Live-verified
against ansible-core 2.21.6:

```
{{ defined | default(missing) }}    -> renders, argument untouched
{{ missing | default(missing2) }}   -> "'missing2' is undefined"
{{ d['nokey'] | default(other) }}   -> the argument IS evaluated
```

krikri's strict `{% %}` block-tag scan (`scan_block_tag_refs`) matched every
bare identifier in a `{% set %}` RHS against the variable scope and raised
for the argument in every one of those shapes, so the whole role var failed
to render and the task aborted where real ran it green.

**Fix.** `scan_inner_ref_skippable?` gained
`block_tag_ref_is_unused_default_argument`: when the scanned identifier is an
argument of a `default`/`d` filter call whose SOURCE operand is a plain chain
that resolves (its root is in scope and no bracketed step statically misses),
the argument is skipped - real never evaluates it. Everything else keeps
today's answer, including the two fatal shapes above (an undefined source
leaves the argument evaluated, so its own undefinedness still fails).

**Fixture.** The role itself (`tasks/`, `defaults/`, `vars/`, `meta/`) at the
round's own version, with an entry play at `localhost`/`connection: local`
and `gather_facts: true` - the role is otherwise untouched, and the failing
task is exactly the role's own. `flags.txt` is `--check`, which is the
role's own check-phase divergence (the `package` task then makes no host
change) and needs no root; the connection-test task skips exactly as it does
on the round's host, which is what leaves `sudo_distribution` undefined.
`expected.out` was captured with `bin/krikri-capture-case` from real
ansible-core 2.21.6.
