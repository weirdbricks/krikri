# Dell-Networking.dellos-logging: bare module name refused at playbook load

- issue: https://github.com/weirdbricks/krikri/issues/2476
- role: Dell-Networking.dellos-logging (galaxy v3.0.0)
- round dir: `logs___1796813988/Dell-Networking_dellos-logging` (round 29946902, krikri 0.9.3577 at commit fc9160027a33)
- phase: cold and warm, everything before the first PLAY line
- task pinned here: `tasks/main.yml`:12, "Provisioning logging configuration
  for dellos9", the first task real refused to load

## What diverged

Real ansible-playbook refused the playbook at LOAD time - exit 4, one
`[ERROR]: couldn't resolve module/action 'dellos9_config'` block carrying the
task's Origin, no PLAY, no recap. krikri ran the play instead: facts gathered,
all six `ansible_network_os`-gated tasks reported `skipping`, exit 0.

The role declares no collections (its `meta/main.yml` names platforms only), so
the round's controller installed none: `dellos9_config` is a name ansible-core
moved out of core, and `ansible_builtin_runtime.yml` routes it to
`dellemc.os9.os9_config`. Real's loader follows that routing entry, cannot
import `dellemc.os9`, and fails the load - which is why the refusal happens even
though every task's `when:` is false on the host.

krikri's own tables recorded `dellemc.os9` nowhere at all (the capture
environment never held it), and `CollectionIndex.bare_resolution` treated any
undecidable redirect chain as "cannot say", i.e. the graceful
unavailable-module flow: a `when:`-false task skipped cleanly. The verdict now
distinguishes a redirect target the capture never saw AT ALL (a definitive miss
- nothing on real's search path can import it, so the playbook load fails) from
a target the capture did see but kept no file tree for (still undecidable, issue
#1744). The playbook-adjacent `collections/` tree keeps its escape: a controller
that really has the collection beside the playbook still runs the task.

The same shape accounts for the round's other six Dell-Networking.dellos-*
roles (`dellos-ntp`, `dellos-snmp`, `dellos-system`, `dellos-users`,
`dellos-vlt`, `dellos-xstp`): each one's first reachable task is a bare
`dellos<6|9|10>_config:`.

## The case

The role's `tasks/main.yml` verbatim, run from the role's own site.yml (the
round's `target` inventory host replaced by the corpus `[local]` one). Nothing
executes: real refuses the load before the first task, so the transcript is the
refusal block alone - 327 bytes on ansible-core 2.21.6, captured with
`bin/krikri-capture-case`.
