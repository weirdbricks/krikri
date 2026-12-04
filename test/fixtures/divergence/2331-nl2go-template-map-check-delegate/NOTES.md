# #2331 - nl2go.hetzner_firewall: check-mode set_fact failure lost the delegate

- Issue: https://github.com/weirdbricks/krikri/issues/2331
- Role: `nl2go.hetzner_firewall` (round round29940020, check phase)
- Class: `line-fatal|check|changed`

**What diverged.** The role delegates its whole `templates/` include chain to
the controller, and in check mode the chain's first task (the `uri:` call) is
skipped by both engines because it does not support check mode. The next task,
`Map origin firewall templates`, then resolves `get_templates_response.json`
against the skipped registration and dies during argument finalization. Real
ansible attributes that failure to the delegate -
`fatal: [testhost -> localhost]` - while krikri printed `fatal: [testhost]`,
dropping the delegate from the fatal line.

**Why this case exists separately from #2327.** Both are this role's check and
cold output in the same round, and both came from the same delegate-inheritance
mechanism: #2327's fix made the tasks an import's `delegate_to:` loads run on
the controller. This case pins the *other* task that round diverged on, the
`set_fact` after the skipped `uri:`, so a regression that loses the delegate
again is caught at the argument-finalization failure too, not only at the
first task of the block.

**Fixture.** The role's own three-file chain, with `tasks/main.yml`,
`templates/main.yml` and `templates/read.yml` verbatim from the round, plus
the `uri:` parameters adapted to a closed loopback port (the round's public
Hetzner Robot API and its credentials cannot run in a corpus case). `--check`
lives in `flags.txt` because this is the check-phase transcript. `become:` is
dropped from the play, exactly as in #2327: it is the round's own play-level
setting and not part of this mechanism, and the failure happens while the
task's arguments are finalized, before any escalation is dispatched.
