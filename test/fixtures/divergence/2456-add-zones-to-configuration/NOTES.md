# robertdebock.dns: Add zones to configuration

- issue: #2456
- role: robertdebock.dns (4.2.0, from galaxy)
- round: round29945002 (logs___1796695281/robertdebock_dns)
- phase: cold and warm (block 27)
- task: Add zones to configuration
- divergence: exit code differs (ansible 0, krikri 2) and the block count drops
  by six (ansible 34, krikri 28)

The task templates `templates/named.conf.j2`, whose zone loop reads
`{{ dns_primary_indicator }}` inside a `{% for zone in dns_zones %}` body.
`dns_primary_indicator` is itself an unrendered template - the role's
vars/main.yml computes it from `_dns_primary_indicator[distribution][major] |
default(...)` - so rendering the file means templating that variable's OWN
value at its point of use. krikri left it raw: the file it staged for
`validate:` carried the expression source verbatim, so `named-checkconf -zj`
rejected it ("expected unquoted string near '{'") and the task failed.

The renderer re-renders exactly the names a template reads (issue #2049 keeps
it from re-rendering the whole scope). That collection walked `{% for %}`
bodies as "never entered" unless a frame gate was armed, which it is not while
names are collected - so a name read ONLY inside a loop body was never
prepared, and a variable whose value is itself a template leaked its source.

## Divergent block

```
ansible: TASK [robertdebock.dns : Add zones to configuration] changed: [testhost]
krikri:  fatal: [testhost]: FAILED! => {"changed": false, "exit_status": 1, "msg": "failed to validate",
                 "stdout": "/root/.ansible/tmp/<TMP>/.source.conf:29: expected unquoted string near '{'"}
```

## Corpus fit

`expected.out` is a fresh capture of `playbook.yml` from real ansible-core
2.21.6. The role's template, defaults and the three indicator maps of its
vars/main.yml are shipped verbatim; only the task's host-state parameters
(owner/group, the BIND install) are dropped, and its `validate:` uses a
marker check in place of `named-checkconf -zj %s` (BIND is not installed on
the case's host) so the same "the candidate file is rejected" failure is
observable in-process.
