# #2619 - dnf_versionlock on a host where dnf really runs

- Issue: https://github.com/weirdbricks/krikri/issues/2619
- Class: output gap (response shapes, command failures, name handling)

**What diverged (live-verified against ansible-core 2.21.6 +
community.general 13.2.0).** The module logic past real's
`get_bin_path("dnf", required=True)` was compared engine to engine on
this Debian box by pointing a task's `environment: PATH` at a fake dnf4
CLI and, for the mount-namespace probes only, bind-mounting a fake
`/etc/dnf/plugins/versionlock.conf` so the module body runs. Found and
fixed:

- krikri hardcoded `/usr/bin/dnf` instead of resolving `dnf` on the
  module process's PATH, so a dnf anywhere else on PATH was reported
  missing. The replayable half of this is the
  `2619-dnf-versionlock-path-lookup` corpus case.
- check mode emitted `locklist_post` (a copy of `locklist_pre`) for
  every state; real appends it only outside check mode, or for
  check-mode `state: clean` as `[]`.
- a non-zero `dnf` exit, an unexecutable dnf (ENOEXEC) and an
  unparsable `repoquery` token each produced krikri's own one-line
  message (or a "Plugin execution failed" crash for the locklist read)
  where real fail_jsons run_command's `cmd`/`rc`/`stdout`/`stderr`/
  `*_lines`, the OSError `exception`, or the parse failure's
  `rc`/`out`/`err`.
- `name: ""` was treated as "no name list" (real's `check_type_list("")`
  is `[""]`, so it runs repoquery with one empty argument); comma
  splitting trimmed each member (real does not); a literal string that
  spells a JSON list was parsed as a list (real keeps it one spec); and
  a literal YAML list now keeps its native members (`None` -> `""`,
  `True` -> `"True"`, containers -> Python repr) through a parser
  marker, like the `dnf`/`yum` modules already had.
- `run_command` expands `$VAR`/`${VAR}` and `~` in every argv element
  before the exec; krikri passed the spec verbatim. The specs lists
  keep the unexpanded text, exactly as real does.

**dnf5.** The module's dnf5 stanza branch is not exercised: a fake
binary whose `realpath` is exactly `/usr/bin/dnf5` cannot be created
unprivileged, and dnf5 itself is upstream's own documented
unsupported target. Its stanza parse was left as it was (it already
mirrors upstream's lines); nothing there was confirmed to diverge.

**Why this task list is live-only.** Every one of those shapes needs
the module body to get past the `plugin versionlock is required` gate,
i.e. a real `/etc/dnf/plugins/versionlock.conf` written by
`dnf-plugin-versionlock`, and the mutating half needs a real dnf4
host's locklist. The suite host has neither, so `task.yml` is run on a
throwaway dnf4 host (real mode, then again with `--check`) and both
engines' debug dump compared. What krikri owns is pinned in-process by
`test/unit/dnf_versionlock_test.cr` against the same fake CLI, and the
PATH lookup itself (the only half reachable before the conf gate) by
the corpus case.
