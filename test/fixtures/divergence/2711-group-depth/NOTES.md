# #2711 - a shallower group_vars file replaced the deeper one

- Issue: https://github.com/weirdbricks/krikri/issues/2711
- Class: inventory variable precedence (group depth inside one tree)

**What diverged.** For a host in `[child]` under `[parent:children]`, real
2.21.6 merges group vars deepest group last, so `group_vars/child.yml`
beats `group_vars/parent.yml`, and any named-group file beats
`group_vars/all.yml`. krikri's second pass could let the shallower parent
file (or `all`) replace the deeper child file.

**Fixture.** One tree with `group_vars/all.yml`, `parent.yml` and
`child.yml` all setting `v_depth`; `v_all` exists only in `all.yml`.
`expected.out` was captured from real ansible-core 2.21.6.
