# #2612 - community.general.make: argument coercion, exec resolution, msg sanitizing

- Issue: https://github.com/weirdbricks/krikri/issues/2612
- Module: `community.general.make` (krikri `plugins/make.cr`)
- Found from: kpg-playbook discovery, `0000*-multi-make-chaos.yml` (6.1%
  divergent share over five weeks). The recorded Nov runs' diffs are gone, so
  this case re-derives the module's whole surface against real
  ansible-playbook 2.21.6 / community.general instead of replaying one kpg
  transcript.

**What diverged at HEAD** (each verified individually against real
ansible-playbook 2.21.6 before any change; the ones below are the ones the
playbook pins):

1. `targets: "{{ list_var }}"` (a whole-span templated list, and a literal
   `targets: []`) reached the plugin as the JSON text `["one","two"]` / `[]`
   and was split on `,` as if it were a plain string: krikri ran
   `gmake '["one"' '"two"]'` and failed where real ran both targets, and
   `targets: []` became the literal target `[]`.
2. A `targets` STRING is split by Ansible's `check_type_list` with NO
   trimming, so `targets: "first, second"` asks make for a target named
   `" second"` and fails. krikri stripped the members and ran a successful
   build real never ran.
3. The path-typed options (`chdir`, `file`, `make`) never went through
   AnsibleModule's `_check_type_path` (`os.path.expandvars` then
   `os.path.expanduser`): `chdir: $PROJ` ran in the engine's own cwd and
   failed with "No rule to make target" where real built the project, and
   `chdir: ~/x` echoed back unexpanded where real echoes the expanded path.
4. `make:` pointing at an EXISTING but non-executable file (or a directory)
   was passed straight to the `cd ... && ...` shell wrapper, which reported
   bash's rc 126 and message. Real's `run_command` Popen's the binary, so an
   existing non-executable file is a spawn failure: rc 13, empty
   stdout/stderr, `msg: "Error executing command."`, and the `cmd` is the
   `-q` command. A bare `make: gmake` and a chdir-relative `make: ./mk` were
   the mirror image: krikri called them missing (a plain `File.exists?` test)
   where real exec'd them through PATH / relative to cwd.
5. `jobs: 2` was echoed back as the string `"2"`; real coerces the option to
   int and registers `2`.
6. A failing rebuild's `msg` was the bare rstripped stderr; real composes it
   as `heuristic_log_sanitize(stderr.rstrip)`, which mangles text that only
   looks like a `user:pass@host` credential.

**Fix**: `plugins/make.cr` now mirrors the module's own preprocessing -
`check_type_list` splitting (no trim, empty members kept, JSON-encoded empty
container decoded), `_check_type_path` expansion of the three path options
(both for the run and for the echoed result), int-typed `jobs` echo, a
`RunCommandFailure.exec_check`-based spawn probe that resolves the binary the
way Popen does (PATH for a bare name, chdir for a relative one), and
`HeuristicLogSanitize` for a check_rc failure's msg.

**Known accepted ambiguity in this case**: a `targets` value that is the
literal STRING `"[]"` is read as the empty list. The parser already collapses
a literal `[]` and a template rendering an empty list onto the same `"[]"`
wire text (`parse_module_params`' empty-container branch), so the three cannot
be told apart; reading it as the empty list matches the two realistic
spellings. The same wire limitation hits a plain YAML list with a comma inside
a member (`targets: ["one,two", "three"]`), but that one is pre-existing and
shared by every module (list params are comma-joined by the parser), so that
spelling is not part of this case.

`expected.out` was captured with `bin/krikri-capture-case` from ansible-core
2.21.6, never from krikri.
