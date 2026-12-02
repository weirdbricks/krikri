# 2203 - aalaesar.install_nextcloud: fact deprecation from a type test on a templated container

- Issue: https://github.com/weirdbricks/krikri/issues/2203
- Role: `aalaesar.install_nextcloud` (ubuntu), round `round29936608`
- Evidence: `logs___1796193418/aalaesar_install_nextcloud/compare_cold.diff`

## What diverged

The role's `defaults/main.yml` declares a trusted-domain list whose members are
fact reads:

```yaml
nextcloud_trusted_domain:
  - "{{ ansible_fqdn }}"
  - "{{ ansible_default_ipv4.address }}"
```

and its first task (`tasks/setup_env.yml`) only TYPE-tests that name:

```yaml
- name: "[ENV] controls nextcloud_trusted_domain type"
  ansible.builtin.fail:
    msg: "New versions require nextcloud_trusted_domain to be declared as a list."
  when: nextcloud_trusted_domain is string
```

ansible-core hands the test the container itself, so no member's own template
runs there and no `INJECT_FACTS_AS_VARS` block prints. The block real prints
belongs to the LATER read that consumes a member (`nextcloud_trusted_domain |
first`, through `nextcloud_instance_name`), so in the round's PLAY RECAP the
role's `defaults/main.yml:40:5` block came out last.

krikri renders a container whole as soon as an expression reads it, so the type
test rendered both members, read `ansible_fqdn` there, and printed the block
FIRST - the same 2093 bytes in a different order (the round's diff shows the
block moved to the top).

## Case

`playbook.yml` runs a trimmed copy of the role: its `defaults/main.yml`
(verbatim), the type-test task (verbatim) and, in place of the role's
db-password lookup (which needs the loop's package installs), a `debug` of the
same `nextcloud_instance_name` value, the read that consumes the member. The
role's `apt:` tasks cannot run in-process. `expected.out` is
`bin/krikri-capture-case`'s capture from ansible-core 2.21.6.

Real's behaviour was verified live against 2.21.6 for the neighbouring shapes
too: `domains is string` and `domains is defined` print nothing, `domains[0] is
string` and a whole-value `{{ domains }}` do print (each at the member's own
declaration).
