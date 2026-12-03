# bitintheskud.ansible-role-ecs-agent: the iptables task on a host that has no iptables

- issue: #2261
- role: bitintheskud.ansible-role-ecs-agent (rocky)
- round: round29938132 (krikri 0.9.3414, commit 28daaf04209d)
- phase: cold and warm (block 5)
- task: `Enable IAM roles for tasks (1)`, the role's
  `roles/bitintheskud.ansible-role-ecs-agent/tasks/main.yml:15`
- divergence:

  ```
  ansible: Failed to find required executable "iptables" in paths: /root/.local/bin:...
  krikri:  Local execution failed: Error executing process: 'iptables': No such file or directory
  ```

  ansible's `iptables.py` main() resolves the binary with
  `module.get_bin_path('iptables', True)` before it frames a single
  command, so a host without the package fails with that bare
  `changed`/`msg` result. krikri's plugin looked for the binary itself,
  and on a miss carried on with the bare executable name - the module
  then reported the spawn failure (plus the `cmd`/`rc`/`stderr` of a
  command that never ran) instead.

- round versions: krikri 0.9.3414, ansible-playbook [core 2.21.6]

## Corpus fit

`expected.out` is a fresh capture of `playbook.yml` from real ansible-core
2.21.6 over this directory. `<WORK>` stands in for the case's scratch
directory.

Adaptations, all of them about running the role's task on localhost:

- the role's task YAML is verbatim; the play is the adaptation (a
  localhost play with the failing task in it).
- the play's `environment:` PATH starts with this case's own `pathbin/`
  and nowhere else from the host may win: `get_bin_path` searches the
  MODULE process's PATH and then `/sbin`, `/usr/sbin`, `/usr/local/sbin`,
  so a recording taken against the developer box's real iptables would pin
  that build's version and refusal text. `pathbin/iptables` is a shim
  that answers the version probe and then refuses with wording no real
  iptables prints, which is what makes the case pin WHICH binary was
  resolved - the half of #2261 that krikri got wrong (it searched the
  controller process's own PATH) - rather than the host's packages.
- why not the round's own transcript: the missing-binary failure needs a
  host with no iptables in its PATH or sbin dirs. That cannot be
  expressed from a playbook on a box that has the package, because
  `get_bin_path` appends the existing sbin dirs itself and real ansible
  therefore finds the host binary exactly as the round's Rocky host did
  not. The fail-fast half of the fix is pinned in-process by
  `test/integration/iptables_test.cr`'s "fails with get_bin_path's own
  message on a host without iptables".
- `inventory.ini` pins the interpreter on the `[local]` host, the only
  spelling both engines read alike.

Capture it with:

    bin/krikri-capture-case test/fixtures/divergence/2261-bitintheskud-ecs-agent-iptables-binary
