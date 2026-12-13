# P4T12ICK.ludus_ar_windows: `win_shell:` task skipped instead of failed

- issue: https://github.com/weirdbricks/krikri/issues/2443
- role: P4T12ICK.ludus_ar_windows (round `logs___1796666191/P4T12ICK_ludus_ar_windows`,
  rock)
- phase: cold + warm (`ansible-playbook` vs `krikri-playbook`)
- task: `Disable Windows Defender in Windows Server windows_domain_controller`,
  `roles/P4T12ICK.ludus_ar_windows/tasks/windows-disable-defender.yml:16` - a
  `win_shell: Uninstall-WindowsFeature -Name Windows-Defender` gated on
  `when: not (ansible_distribution | regex_search("Microsoft Windows 10") or ...)`
- divergence: krikri reported `skipping: [testhost]` and ran on; real fails the
  task with `Action failed: The module interpreter '/usr/bin/pwsh' was not
  found.` (rc=2, recap `failed=1 ... ignored=1`). The extra tasks krikri then
  ran produced the cascade the round's diff shows - block count 8 vs 20, exit
  2 vs 4, and a later `when:` failure on an undefined `splunk_service.services`
  that real never reached.

## What diverged

A role written for Windows targets is run against a Linux host by the
benchmark round, so its `win_*` tasks are all Ansible's PowerShell modules
(`#!powershell` payloads). Real RESOLVES such a module and launches it under
the target's PowerShell interpreter - `module_common`'s `_get_shebang` maps
`#!powershell` to interpreter name `pwsh`, so `ansible_pwsh_interpreter` wins
when the vars carry one and the posix platform default `/usr/bin/pwsh` is
otherwise used. A target without that interpreter answers the payload with
`/bin/sh: 1: /usr/bin/pwsh: not found`, its stdout is no longer module JSON,
and `plugins/action/__init__.py`'s `_parse_returned_data` turns the
deserialization failure into the module-interpreter-not-found action error.

krikri ships no PowerShell module payload (KNOWN_MISSING's no-Windows
non-goal), so those tasks took the generic unported-module path: a warning
line, `skipping:`, and the exit-4 engine-limit accounting - the run continued
where real stops.

The fix resolves the PowerShell interpreter the way `_get_shebang` does and
fails the task through the same interpreter-not-found surface every other
missing interpreter already uses (one shared `InterpreterNotFound` wording +
one result builder), before the unported-module skip can run. A target that
DOES have `pwsh` keeps the graceful skip: real would then run PowerShell code
this engine cannot.

## The case

`windows-disable-defender.yml` is the role's own task file verbatim, included
from a `playbook.yml` that pins the distribution the rock round gathered
(`Rocky`) as an inventory host var so the transcript is machine-independent,
and runs `connection: local` (this box has no `/usr/bin/pwsh`, exactly like
the round's target). `expected.out` is real ansible-playbook 2.21.6's
transcript.
