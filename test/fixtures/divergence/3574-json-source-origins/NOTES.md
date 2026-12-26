# #3574 - errors in a JSON file showed line, column and excerpt

- Issue: https://github.com/weirdbricks/krikri/issues/3574
- Task: a playbook written as JSON, with a `debug` of an undefined name
- Class: tier 1 output (error chain)

**What diverged.** ansible's loader tries `json.loads` before YAML, so nothing
read from a JSON file has a position: the Origin is the path alone, the action
link says `Origin: <unknown>`, and links whose Origin is then identical merge.
krikri parsed the file as YAML and printed positions. A file that is not valid
JSON (a trailing comma) keeps them.

**Fixture.** `expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`. `playbook.yml` holds JSON on purpose.
