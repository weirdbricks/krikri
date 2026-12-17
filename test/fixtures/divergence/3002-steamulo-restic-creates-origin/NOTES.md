# Issue #3002 - steamulo.restic: sibling `args:` value shares the free-form string's deprecation slot

- Issue: https://github.com/weirdbricks/krikri/issues/3002
- Role: `steamulo.restic` (rocky), installed from galaxy at 0.8.0
- Class: output gap (missing INJECT_FACTS_AS_VARS block for the `args:` value)

## What diverged

`tasks/install.yml`'s "Extract restic" task has a free-form `command:` string
and a sibling `args:` mapping, both reading `ansible_system`:

```yaml
- name: Extract restic
  command: "bzip2 -d /tmp/restic_{{ restic_version }}_{{ ansible_system | lower }}_amd64.bz2"
  args:
    creates: "/tmp/restic_{{ restic_version }}_{{ ansible_system | lower }}_amd64"
```

ansible-core templates the free-form string and each `args:` value as separate
templating operations, so it prints one INJECT_FACTS_AS_VARS block per value
(the `command:` value and then `creates:`). krikri marked every param of a
string-form task as the free-form operation, so the `creates:` read was deduped
away and only the `command:` block printed.

## Case

The role is trimmed to that single task plus its real `restic_version` default.
The command fails on the missing input file, which is fine: both engines have
already templated the args and printed the deprecation by then. `expected.out`
is `bin/krikri-capture-case`'s capture from ansible-core 2.21.6.
