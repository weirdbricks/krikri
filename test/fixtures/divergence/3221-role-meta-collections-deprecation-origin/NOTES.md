# #3221 - mondoolabs.mondoo: apt_key/apt_repository deprecation Origins under a role's collections scope

- Issue: https://github.com/weirdbricks/krikri/issues/3221
- Role: `mondoolabs.mondoo` (ubuntu), round `round29966353`
- Evidence: `logs___1797976317/mondoolabs_mondoo/compare_cold.diff`
- Class: output gap - cold and warm PLAY RECAP bytes differ.

## What diverged

The role's `meta/main.yml` declares

```yaml
collections:
  - ansible.windows
```

and its `tasks/pkg_debian.yml` writes bare `apt_key:` and `apt_repository:`
tasks (ansible-core's own builtin-runtime deprecations, removal 2.25).
ansible-core resolves a bare name under a non-empty collections scope by
trying joined candidates such as `ansible.windows.apt_key` and then an
untagged `ansible.legacy.apt_key` candidate (or an untagged
`ansible.builtin.apt_key` candidate when `ansible.builtin` is in the
scope). That rebuilt candidate loses the YAML source tag, so
`record_deprecation` prints the position-less `Origin: <unknown>` block
with the candidate name as its excerpt. krikri ignored the task's
collections scope for builtin deprecations and printed a positioned
`Origin: <WORK>/roles/mondoolabs.mondoo/tasks/pkg_debian.yml:...` block
at the module key instead.

The same untagged resolution path also affects an explicit
`ansible.legacy.apt_key:` spelling (previously echoed as
`ansible.legacy.apt_key` with a positioned Origin) and the result's
`deprecations` entry spelling, which now match real 2.21.6.

## The case

`playbook.yml` is the round's `roles: [mondoolabs.mondoo]` play adapted to
localhost; `roles/mondoolabs.mondoo/` carries the role's `meta/main.yml`,
its apt-key and apt-repository task YAML verbatim from `tasks/pkg_debian.yml`,
and the defaults those tasks reference. `flags.txt` supplies `--check`, so the
tasks' own `when: not ansible_check_mode` skips them on the host while both
engines still emit the load-time warnings. `expected.out` is
`bin/krikri-capture-case`'s capture from ansible-core 2.21.6.
