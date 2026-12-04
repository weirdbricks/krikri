# 2291 - buluma.debug: `debug: var: vars`, the interpreter fact

- Issue: https://github.com/weirdbricks/krikri/issues/2291
- Role: `buluma.debug` (rocky)
- Task: `buluma.debug : Show vars` - `ansible.builtin.debug: var: vars`
- Round: `krikri-role-tester/logs___1796313144/buluma_debug` (the podman
  round the split-off quoted; #2287 fixed the device facts and #2290 the
  connection magic vars it also showed)

## What diverged

The role dumps the whole variable scope, so every gap in the fact/var set
lands in one transcript. What was left after #2290 was krikri's OWN
`ansible_python_interpreter` fact: it made `ansible_facts` carry a
`python_interpreter` entry real's never has, and (for an
`ansible_connection: local` target that pins no interpreter) made
`ansible_python_interpreter is defined` answer True where real answers
False.

ansible never derives that name from a fact. `ansible_python_interpreter`
is a `MAGIC_VARIABLE_MAPPING` name, and `clean_facts` drops every
`ansible_.*_interpreter` key BEFORE `namespace_facts` builds the
`ansible_facts` dict, so on a target that doesn't define one in a variable
layer neither the flat var nor `ansible_facts['python_interpreter']` exists
(live-verified vs 2.21.6 with `connection: local` as both a play keyword
and an inventory var). The one place real seeds it itself is the implicit
localhost - `_create_implicit_localhost` puts sys.executable on that host -
and there it is a VARIABLE, which inventory_parser already mirrors. The
path the gather actually ran under is still reported, as the nested
`ansible_python.executable` fact and (first gather only) as
`discovered_interpreter_python`.

## What the case asserts

`debug: var: vars` cannot be pinned verbatim: every value in it is the
recording host's own facts and environment. The case narrows that task to
the key whose PRESENCE diverged, in both spellings it reached - the
`ansible_facts` dict nested inside the `vars` snapshot the role dumps, and
the bare `ansible_facts` magic var. Both render real's template error for a
missing dict key, which is host-independent, so the transcript (stdout, the
warnings on stderr, and the empty PLAY RECAP) is the same on any host.

`inventory.ini` pins the interpreter on the `[local]` host so the case never
depends on which python3 interpreter discovery finds; the stripped key is
absent either way.

`expected.out` was captured from real ansible-core 2.21.6 with
`bin/krikri-capture-case`.
