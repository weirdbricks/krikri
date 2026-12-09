# amtega.rpmfusion: `Setup operating system packages with dnf` skipped

- issue: #2466
- role: amtega.rpmfusion 2.0.0 (rocky), via its dependency amtega.packages
  4.4.0
- round: round29946717 (`logs___1796798781/amtega_rpmfusion`)
- phase: cold and warm (block 28)
- task: `Setup operating system packages with dnf`,
  `roles/amtega.packages/tasks/packages_os_dnf.yml:3` - a looped
  `ansible.builtin.dnf` install over `packages_os_process_result.packages`,
  with `async: "{{ packages_timeout }}"` / `poll: "{{ packages_poll }}"`
- divergence: krikri printed `skipping: [testhost]` for the whole loop, so the
  play ran on (14 skipped, a later rpmfusion `when:` failing on
  `object of type 'dict' has no attribute 'rc'`) where real ran the task,
  failed it, and stopped the host at `PLAY RECAP` (18 ok / 7 skipped).

## What diverged

Two independent causes, both fixed here.

1. The loop was EMPTY on krikri. `packages_os.yml` passes the module

       python_process_required: >-
         {{ ansible_facts._packages_python_process_required | default(true) }}

   and `prerequisites.yml` sets `_packages_python_process_required` with
   `set_fact`. Real's task executor merges a `set_fact`/`include_vars` result
   into the task VARS only (`_ACTION_WITH_CLEAN_FACTS`), so
   `ansible_facts._packages_python_process_required` is UNDEFINED there and the
   template lands on `default(true)`; only a `cacheable: yes` set_fact also
   reaches the fact cache, which is the store `ansible_facts.*` reads
   (live-verified vs 2.21.6). krikri published every set_fact key into its fact
   store as well, so the template read the `false` the earlier set_fact had just
   stored, the role's own `process` module then dropped its python OS packages,
   and the dnf loop came out empty.

2. Once the loop was non-empty, krikri still ran it SYNCHRONOUSLY: its
   loop-batching eligibility test did not exclude `async:` tasks the way
   `TaskBatcher.needs_controller_control_flow?` already does, so both items
   went through one shared SSH round trip and the `ASYNC FAILED on testhost:
   jid=<jid>` line plus the result's
   `ansible_job_id`/`results_file`/`started`/`finished` keys vanished.

With both fixed, the whole role's transcript on a rockylinux:9 container
matching the round's image is byte-identical to ansible-playbook 2.21.6
(including `ASYNC FAILED`, the dnf `No package python3-virtualenv available.`
failure and its interpreter-probe stderr).

## The case

`playbook.yml` is the role's own two decision steps verbatim - the
`Setup internal facts` set_fact and the `ansible_facts....| default(true)`
read that fed `python_process_required` - run against localhost. The dnf task
itself needs a real Rocky target (real package mutation), so the case stops at
the gate value the loop was built from: `python_process_required=True` on real,
`False` pre-fix (which is the empty loop the round reported). The async half
of the fix is pinned by `test/integration/async_ssh_loop_test.cr`, which needs
a real sshd. `expected.out` is real ansible-playbook 2.21.6's transcript.
