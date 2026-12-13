# #2574 - the passing validate_argument_spec result at -v

- Issue: https://github.com/weirdbricks/krikri/issues/2574
- Class: output gap (result shape)

**What diverged.** The action returns
`{changed: false, msg: "The arg spec validation passed",
validate_args_context: {...}}`. The default (non-verbose) ok line never
prints a msg body, so the engine's display-visible result had dropped the
msg and context - but `-v`/`-vv` dump the whole cleaned result, and a
registered task can read those keys. The synthesized role task's context
carries `{type: role, name, argument_spec_name, path}` while the inline
form's is `{}`.

**Fix.** The display/registered result now always carries the action's own
success keys (the single result hash is displayed and registered), so the
verbose dump matches and the ok line at default verbosity stays bare.

**Fixture.** `flags.txt` runs the case at `-v`: two inline passing tasks
(one satisfying a required option from a play var) and a `roles:` play
whose validation task passes. `expected.out` was captured from real
ansible-core 2.21.6 with `bin/krikri-capture-case`.
