# 2630 - add_host's argument and result shapes

- Issue: https://github.com/weirdbricks/krikri/issues/2630
- Playbook: hand-written from the review the issue asked for (the shape of
  every task is one a kpg `add_host` chaos playbook or an ordinary role
  produces; the issue's own two stats rows turned out to be owned by #930
  and #2187). Real's transcript: `ansible-core 2.21.6`,
  `bin/krikri-capture-case`.

## What diverged

`ansible.builtin.add_host` actions are the whole task, so every argument
shape below is real logic, all of it live-verified against 2.21.6:

1. **The registered `add_host.host_vars` is the TASK's own args only**,
   minus Ansible's `special_args` (`name`, `hostname`, `groupname`,
   `groups`). krikri reported the host's ACCUMULATED vars, so re-adding an
   inventory host echoed that host's inventory vars
   (`ansible_connection`, `ansible_python_interpreter`) into the result.
2. **Host vars keep their YAML types** - `ansible_port: 2222` is an int,
   `some_float: 1.5` a float, `some_bool: true` a bool, `none_var: ~` None
   - and their keys come back SORTED (`aa_var` before `zz_var` however the
   task wrote them). krikri stored every one as its demoted text, and
   leaked `__crystal_ansible_none__` for a null.
3. **The group source is the FIRST PRESENT of
   `groupname`/`groups`/`group`, even when that value is null**, and it is
   gated on Python truthiness: `groupname: ~` means no groups (`groups: 5`
   after it is never type-checked), and `0`, `false`, `""`, `[]` and `{}`
   all mean no groups. krikri skipped a null and fell through to the next
   key, and turned the falsy literals into groups named `0`/`False`/`{}`.
4. **Group members are deduped against their UNSTRIPPED text** and then
   stripped: a list `[dup, dup, " dup "]` is `['dup', 'dup']` and a string
   `"a, b , c,a"` is `['a', 'b', 'c']`. krikri did no dedupe at all
   (`['dup', 'dup', 'dup']`, `['a', 'b', 'c', 'a']`).
5. **`changed` is real's own bookkeeping**: false when the host already
   exists, already has these exact vars and is already in the named groups
   (`ok:` + recap `changed=0` + no handler notification), true for a new
   host, a var that differs, a group this creates or one the host joins.
   krikri always reported `changed: true`, so a re-add printed `changed:`
   and bumped the recap.
6. **A `host:port` name is split** (`parse_address(new_name,
   allow_ranges=False)`) and the port re-added as the int host var
   `ansible_ssh_port`, overwriting a `ansible_ssh_port` the task passed;
   krikri kept the whole string as the host name. A name `parse_address`
   cannot validate keeps its port (`a:b:22`, `h/a:22`, `h[1:3]:22`).

## What this case pins

One local host, one task per shape above, plus the resulting group
memberships. Nothing touches the machine.

`expected.out` is real ansible-playbook 2.21.6's transcript for this
playbook and inventory, captured with `bin/krikri-capture-case`, never
krikri's own output.

## Deliberately not pinned here

- `groups: ["a,b"]` (one group name containing a comma) now stays one
  group, but real also prints `[WARNING]: Invalid characters were found
  in group names but not replaced, use -vvvv to see details`, which
  krikri has no group-name sanitizer warning for - the cosmetic warning
  tier of `KNOWN_MISSING.md`, not pinned.
- A non-empty MAPPING group source (`groups: {a: 1}`) now fails with real's
  "Groups must be specified as a list." and the two-segment `[ERROR]`
  block, but real's caused-by Origin points at the mapping's first KEY
  (`9:9` for `a: 1`) where krikri's param-origin scan lands on the
  `groups:` key's own column. `param_value_origin` has no position for a
  multi-line container value; not pinned.
