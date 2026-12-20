# 3115 - discovered_interpreter_python never rides a delegated setup

- Issue: https://github.com/weirdbricks/krikri/issues/3115 (kpg campaign
  signature 406f6d066ebe)
- Modules: `setup`
- Class: tier-2 structured output (registered result + fact store)

## What diverged

Real stamps `discovered_interpreter_python` onto a setup result only when
the task was NOT delegated or carried `delegate_facts: true` - issue
#2680's rule for every module's interpreter-discovery stamp. A
`setup: {filter: <matching nothing>}` delegated without `delegate_facts`
therefore registers `ansible_facts: {}` and stores nothing on any host,
where krikri stamped the discovered interpreter into the result and the
origin host's fact store.

## Why

The fact gatherer stamps the discovery result itself (the "W1" rule: the
FIRST setup invocation per host per run carries it regardless of filter),
gated only on `_first_gather`. #2680's delegation rule lives in the
executor's `stamp_interpreter_discovery`, which deliberately leaves
setup/gather_facts results alone ("they already carry both from the
gatherer") - so the gatherer's own stamp never saw it. The executor now
threads the verdict (`_stamp_discovery_fact`, the same
`!task.delegate_to || task.delegate_facts?` computation the dnf
`_ansible_action_facts` flag uses) and the gatherer gates the stamp on
it; the discovery WARNING still rides every result, exactly as #2680
pinned.

## Fixture

Minimal repro (two delegated setups - without and with `delegate_facts:`
- whose filters match nothing, probing both results and both stores; the
contrast is the pin). The inventory pins NO interpreter: the stamp only
exists where discovery runs, like
`2680-delegated-hostvars-extra-discovery`. `expected.out` captured from
real ansible-core 2.21.6 with `bin/krikri-capture-case`.
