# srsp.oracle-java: `_AnsibleTaggedFloat` in `| length` failure text

- issue: #2093
- role: srsp.oracle-java
- round dir: /home/labros/git_work/krikri-role-tester/logs___1796038575/srsp_oracle-java
- phase: cold and warm (block 18)
- task: Set general internal variables for java > 8
- divergence: the task fails on both engines, but the filter-plugin error text
  named the float's Python class differently: ansible says
  `object of type '_AnsibleTaggedFloat' has no len()`, krikri said
  `object of type 'float' has no len()`.

## Why

Ansible's yaml loader tags every scalar it reads from a yaml document, so the
`0.1` the role's `defaults/main.yml` maps `java_version: 13` to (and which
`Set java subversion` copies through set_fact) is an `_AnsibleTaggedFloat`.
Only a numeric literal written in the expression itself is a plain Python
`float` (and a gathered fact is untagged too). krikri's translation of the
engine's TypeError had the untagged name hardcoded.

## Corpus fit

`playbook.yml` runs the role's own `Set java subversion`, `Log subversion` and
`Set general internal variables for java > 8` tasks verbatim from
`roles/srsp.oracle-java/tasks/set-jdk-vars.yml`, with the play-var values the
round saw. It needs no host state, so it replays in-process.

`expected.out` is the captured real ansible 2.21.6 transcript:

    bin/krikri-capture-case test/fixtures/divergence/2093-srsp-oracle-java-len-tagged-float
