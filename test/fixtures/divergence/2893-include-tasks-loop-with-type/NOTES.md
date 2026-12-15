# #2893 - loop_with on an include must be a string

- Issue: https://github.com/weirdbricks/krikri/issues/2893
- Class: behaviour (exit code and output, load-time)

**What diverged.** `loop_with: [1]` on an `include_tasks:` line ran the
include on krikri (rc 0), where ansible-core refuses the whole run at
load time:

    The field 'loop_with' is supposed to be a string type, however the
    incoming data structure is a <class '..._AnsibleTaggedList'>

with the Origin at the value (`loop_with:`'s list), rc 4.

**Why.** `loop_with:` is on both allowlists because it is Task's
deprecated loop spelling, but `loop_with` is declared `isa='string'`, and
`Base.validate` (the only parse-time type check) fires after the field
loaders - so an invalid `vars:`/`loop_control:` on the same line still
wins, which the spec pins. `validate_loop_with_type` reproduces that
check for both include families, including the static import path, whose
`load_data` reaches the same validate() before check_options.

`a.yml` never opens: the refusal happens while loading the task list.
