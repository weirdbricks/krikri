# #2571 - include_vars: dir: failures and hash_behaviour: merge

- Issue: https://github.com/weirdbricks/krikri/issues/2571
- Class: krikri `include_vars` action/executor path (`dir:` walk, `hash_behaviour:`)

Found by replaying the issue's option matrix against real ansible-playbook
2.21.6 at 0.9.3690. Three root causes, all in the same executor path:

1. **A `dir:` rejection was reported as an args-templating failure.** Real
   does its directory checks inside the action plugin (`--` unknown
   extension, "must be stored as a dictionary/hash", "is not a directory",
   "<path> directory does not exist"), so its result is the ordinary
   action failure: `ansible_facts`, `ansible_included_var_files`,
   `changed: false`, `message`, `msg: "Task failed: Action failed: Unknown
   error."` under a bare `[ERROR]` block. krikri printed the
   `Finalization of task args for 'ansible.builtin.include_vars' failed:
   Error while resolving value for 'dir': ...` chain instead, with no
   `message`/`ansible_included_var_files` keys at all.
2. **The walk listed nothing it had already loaded.** Real walks and loads
   in one pass, so a rejection mid-walk still lists the paths it loaded
   before it (their values are discarded - real breaks out before
   `results.update`). krikri collected every candidate first, then loaded,
   so `ansible_included_var_files` was always empty.
3. **`hash_behaviour: merge` did nothing.** Real's action combines the
   loaded dict with what the variable already held (`combine_vars(existing,
   results, merge=True)`), so a nested mapping the file does not mention
   survives; krikri always overwrote. `replace` stays a plain overwrite.

The two directory messages also name the path real's `_set_root_dir` built
(absolute, joined onto the file the task came from, or the role's `vars/`
directory) rather than the raw argument, and a `dir:` file that is not a
mapping now fails instead of silently loading nothing.

Still divergent at this commit, deliberately not fixed here (all are the
`AnsibleError`/`TypeError` texts of Python internals):

- `files_matching:`/`ignore_files:` with a regex Python rejects: real
  surfaces `re`'s own message ("unterminated character set at position 0"),
  krikri says "Invalid regular expression: ...".
- a non-integer `depth:`: real crashes comparing int to the tagged value
  ("'>' not supported between instances of 'int' and '_AnsibleTaggedStr'"),
  krikri invents "include_vars: invalid depth: ...".
- a YAML syntax error in a **dir:** file: real lets the parser error escape
  the action, so the failure has a `<<< caused by >>>` chain origin'd at the
  var file and only `changed`/`msg` in the fatal; krikri reports it as an
  action failure (message text already matches).
- a project-level `hash_behaviour = merge` (ansible.cfg /
  `ANSIBLE_HASH_BEHAVIOUR`): real then merges every variable layer, a
  setting krikri does not model. The task-level `hash_behaviour: merge`
  argument merges in both engines regardless, which is why the fix keys off
  the argument alone.
- the deprecation warning for a bare-string `ignore_files:` printed without
  real's `Origin:` + source excerpt + "Use a list of strings instead." hint
  (cosmetic warning tier). FIXED later, along with its placement, in the
  #3003 audit follow-ups - see `3003-include-vars-ignore-files-order/`.

`expected.out` was captured with `bin/krikri-capture-case` from
ansible-core 2.21.6, never from krikri.
