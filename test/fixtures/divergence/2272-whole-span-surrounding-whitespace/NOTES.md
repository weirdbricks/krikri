# buluma.victoriametrics: Defined version msg loses its trailing space

- issue: https://github.com/weirdbricks/krikri/issues/2272
- role: buluma.victoriametrics (ubuntu, warm + check phases)
- round dir: /home/labros/git_work/krikri-role-tester/logs___1796291585/buluma_victoriametrics
- phase: warm (block 12) and check (block 12)
- task: Defined version (`roles/buluma.victoriametrics/tasks/main.yml:82`)
- divergence: bytes differ (126 B ansible, 125 B krikri)

## What diverged

The role builds its version fact with a YAML value that carries a literal
trailing space:

```yaml
victoriametrics_version2: "{{ __victoriametrics_current_version_output.stdout_lines[0].split('-')[5] | regex_search('[0-9.]+') }} "
```

Ansible native-types a template only when its whole parsed AST is one output
node, i.e. the string is exactly `{{ expr }}` with nothing else in it; the
space here is a second `TemplateData` node, so `Environment.concat` joins the
two nodes and the value stays a str, `"1.156.0 "`. krikri stripped the value
before deciding it was a whole span and printed `"1.156.0"`.

## Why the case stubs the version output

Installing victoriametrics cannot run in-process, so the
`__victoriametrics_current_version_output` a real install supplies is pinned in
the playbook's vars. Both tasks, including their `when:`, are the role's own
verbatim YAML, and `roles/buluma.victoriametrics/` is the role tree the round
ran.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
