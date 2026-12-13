# #2715 - INI section headers with a trailing comment were parsed as hosts

- Issue: https://github.com/weirdbricks/krikri/issues/2715
- Class: inventory parse (INI section header shape)

**What diverged.** Real ansible's ini plugin section regex allows trailing
whitespace and a `#` comment after the closing `]`; ansible's own EXAMPLES
write `[apache:children] # child groups ...`. krikri required the stripped
line to END with `]`, so `[web] # my web hosts` became a host line: the run
targeted hosts literally named `[web]` and `[web:vars]` in `ungrouped`,
`web1` was never a host, and the `[web:vars]` block (here `color=blue`) was
lost. `parse_ini` now matches real's section shape, rejects an unknown
section tag (`[web:bogus]`) and a bracket line that is not a valid section,
and accepts the trailing comment.

**Fixture.** The inventory's own `[web] # comment` / `[web:vars] # comment`
headers are the trigger; the playbook only prints the host name, groups and
the group var. `expected.out` was captured from real ansible-core 2.21.6.
