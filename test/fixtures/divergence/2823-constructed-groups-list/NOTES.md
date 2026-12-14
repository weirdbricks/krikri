# #2823 - constructed: a non-string `groups:` entry is not a condition

- Issue: https://github.com/weirdbricks/krikri/issues/2823
- Class: inventory plugin (`constructed` `groups:` option values)

**What diverged.** ansible-core 2.21.6's
`Constructable._add_host_to_composed_groups` passes each `groups:` value
straight to `Templar.evaluate_conditional`, with no normalization. That
templar method (`_normalize_and_evaluate_conditional`) handles only three
shapes:

- a bare YAML boolean is returned as the condition's own result;
- `null` is the empty-conditional error;
- anything else that is not a string raises
  `Conditional expressions must be strings.`

A LIST is no longer special-cased per item: `groups: {made: [true]}` and
`groups: {made: ["inventory_hostname == 'app1'"]}` both fail the same way.

krikri expanded a list into one condition per item (`groups: {made:
[true]}` became the string "true" and added the host), silently ignored a
dict, number or null, and silently ignored a bare boolean (`true` grouped
nobody). The list case additionally leaked a Crystal `Cast from Bool to
String failed` warning block into the transcript.

**Real behavior, live-verified against ansible-core 2.21.6** with
`ansible-inventory -i <dir> --list` and `ansible-playbook`:

| `groups:` value | `strict: false` | `strict: true` |
| --- | --- | --- |
| `[true]` | host not grouped, no output | source fails: `Could not add host app1 to group made: Conditional expressions must be strings.` |
| `["inventory_hostname == 'app1'"]` | host not grouped, no output | same non-string wording |
| `{made: true}` | host not grouped, no output | same non-string wording |
| `5` | host not grouped, no output | same non-string wording |
| `true` | host grouped | host grouped |
| `false` | host not grouped | host not grouped |
| `null` (or `''`) | host not grouped, no output | source fails: `Could not add host app1 to group made: Empty conditional expressions are not allowed.` |

Under both strict settings the failing FILE is dropped from the inventory
while the directory's other sources keep their hosts and the run exits 0;
`strict: true` only turns the silence into real's inventory warning.

**Fix.** `apply_constructed_groups` no longer builds a list of condition
strings: it hands the raw YAML value to `constructed_group_condition`,
which returns a bare bool, maps `null` to the empty-conditional message,
and raises the non-string message for a list, dict, number or datetime.
A string still goes through the existing empty/delimiter/conditional
handling from #2807. The message text is shared as
`ConditionalEvaluator::NON_STRING_CONDITIONAL_MESSAGE`.

**Fixture.** `inventory.ini/` is the directory inventory (`00-hosts.ini`
declares `app1` under `[app]`, then `01-constructed.yml` carries one
`groups:` entry per shape above at `strict: false`). The playbook prints
`group_names`, which is `["app", "from_bool", "from_string"]` on real
ansible-core 2.21.6: only the bare boolean and the ordinary string
condition (`ansible_connection == 'local'`, a host var this case pins)
group the host, and nothing is printed for the refused entries.
The transcript also pins that krikri emits NO extra warning for the list,
which is what it used to leak. `env.txt` pins `PYTHONWARNINGS=ignore` for
this box's capture-machine cryptography warning (same as 2723).

**Not pinned here: `strict: true`.** Real wraps the failure in the full
per-plugin `auto`/`yaml`/`ini` block with its `<<< caused by >>>` chain,
and krikri reports one failure per source and drops the whole directory
where real drops only the constructed FILE, so a strict-failure transcript
cannot be pinned byte for byte in this corpus (the same limit #2723 and
#2807 record). The unit specs in `test/unit/inventory_plugins_test.cr`
assert real's strict wording for the list, list-of-strings, dict, int and
null shapes instead.
