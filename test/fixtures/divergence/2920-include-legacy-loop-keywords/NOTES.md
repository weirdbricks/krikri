# #2920 - a dynamic include's legacy with_<lookup>: keyword other than with_items did not loop

- Issue: https://github.com/weirdbricks/krikri/issues/2920
- Class: behaviour (task run count, recap counters)

**What diverged.** `include_tasks:` (and `include_role:`) with a legacy
lookup keyword such as `with_dict:` ran the include ONCE with `item`
unbound where ansible loops once per lookup result: real prints two
`included: <WORK>/a.yml for localhost => (item={...})` lines and recaps
`ok=4`, krikri printed one bare include line and recapped `ok=2`. The
include parsers only ever parsed `loop:`, `with_items:`, `with_list:`,
`with_first_found:` and `with_subelements:`, so every other keyword
(`with_dict`, `with_nested`, `with_together`, `with_indexed_items`,
`with_sequence`, `with_fileglob`, `with_file`, `with_flattened`,
`with_filetree`) fell through with no loop at all.

**Why.** In ansible, `TaskInclude`/`IncludeRole` ARE Tasks and carry the
same loop attributes, so `Task.preprocess_data` rewrites any resolvable
`with_<lookup>:` into `loop: "{{ lookup(...) }}"` on an include line
exactly as it does on a module task. krikri's include parsers have their
own branch chain, which duplicated only part of the ordinary task
parser's dedicated keyword branches. Those branches now live in one
shared `parse_native_loop_keywords` used by both, and the include
executor resolves the deferred forms (`with_dict:` terms,
`with_fileglob:`, `with_file:`) the same way the ordinary task path does.
