# #2424 - cmusei.silk: cmusei.fixbuf's "Ensure the crb repository is enabled on rockylinux & alma" was skipped as an unimplemented plugin

- issue: #2424 (https://github.com/weirdbricks/krikri/issues/2424)
- role: cmusei.silk (rocky, round `logs___1796629035/cmusei_silk`)
- phase: cold and warm (both `compare_cold.diff` / `compare_warm.diff`)
- task: `roles/cmusei.fixbuf/tasks/main.yml:38`
  (`Ensure the crb repository is enabled on rockylinux & alma`)
- divergence: task results differ: ansible=[changed] cold / [ok] warm,
  krikri=[skipping] - and everything after it diverges too: the role's next
  task (`make sure necessary packages are installed`) fails under krikri with
  `No package doxygen available.`, 12 blocks against real's 18, exit codes
  2 vs 4.

## What diverged

cmusei.silk depends on cmusei.fixbuf, whose task is a
`community.general.dnf_config_manager` call enabling Rocky 9's `crb`
repository. krikri had no plugin for the module, so the task took the
graceful unavailable-module skip - `skipping:`, the engine-limit exit 4 and
`Task 'Ensure the crb repository is enabled on rockylinux & alma' uses
unimplemented plugin: community.general.dnf_config_manager` - while real ran
it (`changed:` on the cold run, `ok:` on the warm one).

crb is the repo carrying doxygen, libpcap-devel and swig, so skipping it does
not stay a cosmetic skip: the role's very next `package:` task then fails
under krikri with `["No package doxygen available.", "No package
libpcap-devel available.", "No package swig available."]`, which stops the
play several blocks before real's own failure (real got as far as the fixbuf
tarball download, which failed on the round host's network).

## Fix

`plugins/dnf_config_manager.cr` is a FULL port, not a probe-only one: the
module never touches python-dnf, it only drives `/usr/bin/dnf` through
`run_command`, so every branch of it is reachable on the RHEL-family targets
this engine supports - main()'s hard-coded `os.path.exists("/usr/bin/dnf")`
check, the `dnf repolist --all --verbose` read (with its two parse refusals),
`dnf config-manager --assumeyes --set-<state>`, then the post read that
proves the change took. The parse/pack/argv logic lives in
`src/krikri/plugin_helpers/dnf_config_manager.cr` so the specs can pin it
without a dnf host.

Every observable path was verified against real ansible on a Rocky 9
container (`dnf 4.14.0`, plus `dnf-plugins-core` for `config-manager`): the
same playbook printed byte-identical transcripts through an enable and the
reverse disable, the `--check` result (whose `repo_states_post` key real never
inserts, and whose registered key order matches too), the unknown-repo-id
failure, the bad-`state` choices failure and the unsupported-parameter
failure.

## Case adaptations

- `playbook.yml` is the round's task copied verbatim (including its `when:`),
  reduced to the one task that diverged. The task's own condition only holds
  on Rocky/AlmaLinux 9, so the play pins `ansible_distribution: Rocky` and
  `ansible_distribution_major_version: "9"` - otherwise this Linux controller
  skips the task on BOTH engines and the case pins nothing. `gather_facts` is
  off for the same reason (and because real 2.21.6 gathers without printing a
  task while krikri prints its Gathering Facts block, a separate divergence).
- This box has no `/usr/bin/dnf`, so the case pins main()'s binary check - a
  branch the round's Rocky host never reached, but the first thing every
  dnf-less host hits. The changed/ok half needs a real dnf host and cannot run
  in-process; the port's whole dnf interaction is a CLI call, so the
  in-process case covers the module's own code and the live Rocky run above
  covers dnf's answers.
- `envcoll/` ships community.general 12.5.0's `dnf_config_manager` module (the
  release krikri's collection snapshot names), pinned through `env.txt`'s
  `ANSIBLE_COLLECTIONS_PATH=envcoll` for the same reason case #2197 does: the
  community package bundles a newer release (13.5.1 here), and v13.1.0 changed
  this module's `DNF_BIN` handling to a `get_bin_path` lookup, which words the
  missing binary differently. `expected.out` is a real ansible-core 2.21.6
  capture (`bin/krikri-capture-case`, exit 2).
