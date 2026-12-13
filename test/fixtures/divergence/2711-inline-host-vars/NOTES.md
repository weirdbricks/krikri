# #2711 - an inline host var outranked host_vars

- Issue: https://github.com/weirdbricks/krikri/issues/2711
- Class: inventory variable precedence (inline host line vs vars files)

**What diverged.** Real 2.21.6 ranks an inventory file's inline host line
above every group_vars layer but BELOW a host_vars file. krikri's
set-if-absent model kept whatever the inventory line had already set, so
`v_inline=inline` beat `host_vars/web1.yml: v_inline: host_file`.

**Fixture.** The issue's own repro: one `[web]` host with two inline vars.
`host_vars/web1.yml` supplies one key and `group_vars/web.yml` the other,
so the transcript pins both halves: the host_vars file wins `v_inline`,
while the inline line still wins `v_group` over group_vars. `expected.out`
was captured from real ansible-core 2.21.6.
