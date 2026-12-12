# #2680 - delegated dumps omitted the discovery fact/warning and extra vars in hostvars

- Issue: https://github.com/weirdbricks/krikri/issues/2680
- Class: output gap - a delegated task's registered result, `hostvars` and
  `ansible_delegated_vars` dumps

## What diverged

On a `gather_facts: false` play the first python-module contact runs
interpreter discovery in real ansible: the play host's result carries
`ansible_facts: {discovered_interpreter_python: ...}` (stored under the
delegate only with `delegate_facts: true`) and a `warnings` entry naming
the ORIGIN host, and the same fact is then readable through
`hostvars[<delegate>]` and `ansible_delegated_vars[<delegate>]`. krikri
stamped discovery only on a setup/gather, so a plain `shell:`-first play
showed none of it. Separately, `build_hostvars` never merged `@extra_vars`,
so `-e` values were missing from every `hostvars[h]` entry (and from the
nested hostvars inside `ansible_delegated_vars`) even though they were in
each host's own scope.

## What this case pins

Two local hosts, an `-e` extra var (flags.txt), a delegated
`shell:` + `delegate_facts: true` first contact, then reads of the
registered result's facts/warnings, both hosts' extra var through
hostvars, the delegate's nested facts/top-level fact through hostvars, and
the same set through `ansible_delegated_vars` (including its nested
hostvars). The inventory deliberately does NOT pin
`ansible_python_interpreter`: discovery is the behaviour under test, and
both engines discover the same first fallback on this machine.

`expected.out` is real ansible-playbook 2.21.6's transcript for this
playbook and inventory, captured through the same scratch-HOME /
stdout-then-stderr normalization as the other corpus cases, never
krikri's own output.
